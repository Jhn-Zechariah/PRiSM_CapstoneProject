import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:prism_app/core/services/account_cache_policy.dart';

import '../domain/sprinkler_recommendation.dart';

class SprinklerRead<T> {
    const SprinklerRead(this.value, {required this.fromCache, this.hasMore});

  final T? value;
  final bool fromCache;
  final bool? hasMore;
}

/// The history query surface used by the Sprinkler Logs screen.
abstract interface class SprinklerLogsRepository {
  Stream<SprinklerRead<List<SprinklerRun>>> watchRuns({
    DateTime? from,
    DateTime? until,
    int? limit,
    ActivationMode? mode,
  });
}

class SprinklerRepository implements SprinklerLogsRepository {
  SprinklerRepository(this.uid, FirebaseFirestore firestore)
    : _logs = firestore.collection('sprinkler_logs'),
      _cycle = firestore.doc('sprinkler_state/reassessment');

  final String uid;
  final CollectionReference<Map<String, dynamic>> _logs;
  final DocumentReference<Map<String, dynamic>> _cycle;

  bool get isCurrentAccount => uid == AccountCachePolicy.currentUid;

  bool _accept(bool isFromCache) => AccountCachePolicy.acceptsSnapshot(
    requestUid: uid,
    activeUid: AccountCachePolicy.currentUid,
    isFromCache: isFromCache,
  );

  Stream<SprinklerRead<DryingCycle>> watchCycle() =>
      _cycle.snapshots(includeMetadataChanges: true).map((snapshot) {
        final cached =
            snapshot.metadata.isFromCache || snapshot.metadata.hasPendingWrites;
        return SprinklerRead(
          _accept(cached) ? decodeCycle(snapshot.data()) : null,
          fromCache: cached,
        );
      });

  @override
  Stream<SprinklerRead<List<SprinklerRun>>> watchRuns({
    DateTime? from,
    DateTime? until,
    int? limit,
    ActivationMode? mode,
  }) {
    Query<Map<String, dynamic>> query = _logs.orderBy(
      'timestamp',
      descending: true,
    );
    // Keep every legacy activation value that [_activationMode] decodes as the
    // selected mode, so server-side filtering matches the old client filter.
    final types = switch (mode) {
      ActivationMode.manual => const ['manual', 'LAN', 'lan', 'cloud'],
      ActivationMode.automatic => const [
        'automatic',
        'auto',
        'schedule',
        'scheduled',
      ],
      null || ActivationMode.unknown => null,
    };
    if (types != null) query = query.where('type', whereIn: types);
    if (from != null) {
      query = query.where(
        'timestamp',
        isGreaterThanOrEqualTo: Timestamp.fromDate(from),
      );
    }
    if (until != null) {
      query = query.where('timestamp', isLessThan: Timestamp.fromDate(until));
    }
    if (limit != null) query = query.limit(limit);
    return query.snapshots(includeMetadataChanges: true).map((snapshot) {
      final cached = snapshot.metadata.isFromCache;
      final records = _accept(cached)
          ? deduplicateRuns(
              snapshot.docs
                  .map((doc) => decodeRun(doc.id, doc.data()))
                  .whereType<SprinklerRun>(),
            )
          : null;
            return SprinklerRead(
        records,
        fromCache: cached,
        hasMore: limit != null && snapshot.docs.length >= limit,
      );
    });
  }
}

DateTime? sprinklerTimestamp(Object? value) {
  final date = switch (value) {
    Timestamp time => time.toDate(),
    String text => DateTime.tryParse(text),
    _ => null,
  };
  return date != null && date.year >= 2020 ? date.toUtc() : null;
}

DateTime? _epochSeconds(Object? value) =>
    value is int && value >= 1577836800 && value <= 4102444800
    ? DateTime.fromMillisecondsSinceEpoch(value * 1000, isUtc: true)
    : null;

String? _text(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;

int? _nonnegativeInt(Object? value) =>
    value is int && value >= 0 ? value : null;

ActivationMode _activationMode(Object? value) => switch (value) {
  'manual' || 'LAN' || 'lan' || 'cloud' => ActivationMode.manual,
  'automatic' ||
  'auto' ||
  'schedule' ||
  'scheduled' => ActivationMode.automatic,
  _ => ActivationMode.unknown,
};

SprinklerTelemetry decodeTelemetry(
  Map<String, dynamic> data, {
  required DateTime receivedAt,
  required bool online,
  required bool fromLan,
}) {
  final sampleAt = sprinklerTimestamp(data['timestamp']);
  final relayReportedAt = _epochSeconds(data['sprinklerStateEpoch']);
  final startedAt = _epochSeconds(data['sprinklerRunStartEpoch']);
  final plannedEndAt = _epochSeconds(data['sprinklerRunEndEpoch']);
  final relayTime = relayReportedAt ?? sampleAt;
  final stateIsCurrent =
      fromLan ||
      (relayTime != null &&
          relayTime.difference(receivedAt) <= const Duration(seconds: 5));

  return SprinklerTelemetry(
    receivedAt: fromLan || relayTime == null || relayTime.isAfter(receivedAt)
        ? receivedAt
        : relayTime,
    sampledAt: sampleAt,
    measurements: SprinklerMeasurements.fromFields(data),
    online: online && stateIsCurrent,
    isRunning: data['sprinkler'] is bool ? data['sprinkler'] as bool : null,
    reportsRunLogs: data['sprinklerTelemetryVersion'] == 2,
    runId: _text(data['lastSprinklerRunId']),
    startedAt: startedAt,
    humidityPeak: SprinklerMeasurements.sensorNumber(
      data['sprinklerPeakHumidity'],
      min: 0,
      max: 100,
    ),
    humidityPeakAt: _epochSeconds(data['sprinklerPeakHumidityEpoch']),
    plannedEndAt:
        relayReportedAt != null &&
            startedAt != null &&
            plannedEndAt != null &&
            plannedEndAt.isAfter(startedAt) &&
            plannedEndAt.isAfter(relayReportedAt) &&
            plannedEndAt.difference(startedAt) <= const Duration(days: 1)
        ? plannedEndAt
        : null,
    mode: _activationMode(data['sprinklerRunMode']),
    waterTooLow:
        (SprinklerMeasurements.sensorNumber(
              data['waterPct'],
              min: 0,
              max: 100,
              valid: data['waterValid'],
            ) ??
            100) <=
        15,
  );
}

DryingCycle decodeCycle(Map<String, dynamic>? data) => DryingCycle(
  runId: _text(data?['runId']),
  completedAt: sprinklerTimestamp(data?['completedAt']),
  observedOffAt: sprinklerTimestamp(data?['observedOffAt']),
  intervalMinutes: _nonnegativeInt(data?['intervalMinutes']),
  reassessAt: sprinklerTimestamp(data?['reassessAt']),
  pendingRunId: _text(data?['pendingRunId']),
  unloggedAt: sprinklerTimestamp(data?['unloggedAt']),
);

SprinklerRun? decodeRun(String id, Map<String, dynamic> data) {
  final timestamp = sprinklerTimestamp(data['timestamp']);
  if (timestamp == null) return null;
  final seconds = _nonnegativeInt(data['durationSec']);
  final endedAt = sprinklerTimestamp(data['endedAt']);
  final enhanced = data['schemaVersion'] == 2;
  final compact =
      data['schemaVersion'] == null &&
      data['status'] == null &&
      endedAt != null &&
      !endedAt.isBefore(timestamp) &&
      seconds != null;
  final compactObserved = compact && id.startsWith('observed_');
  final status = switch (data['status']) {
    'completed' => RunStatus.completed,
    'interrupted' => RunStatus.interrupted,
    'failed' => RunStatus.failed,
    'in_progress' => RunStatus.inProgress,
    'observed' => RunStatus.observed,
    _ when compactObserved => RunStatus.observed,
    _ when compact || (!enhanced && seconds != null && seconds > 0) =>
      RunStatus.completed,
    _ => RunStatus.unknown,
  };
  final start =
      status == RunStatus.failed ||
          (status == RunStatus.observed && !compactObserved) ||
          (enhanced && data['startConfirmed'] != true)
      ? null
      : timestamp;
  final duration =
      seconds != null &&
          seconds <= 86400 &&
          status != RunStatus.failed &&
          (status != RunStatus.observed || compactObserved)
      ? Duration(seconds: seconds)
      : null;
  final confirmedEnd =
      status == RunStatus.observed || status == RunStatus.failed
      ? null
      : endedAt ??
            (!enhanced &&
                    status == RunStatus.completed &&
                    start != null &&
                    duration != null
                ? start.add(duration)
                : null);
  return SprinklerRun(
    id: id,
    recordedAt: timestamp,
    startedAt: start,
    completedAt:
        confirmedEnd != null && (start == null || !confirmedEnd.isBefore(start))
        ? confirmedEnd
        : null,
    duration: duration,
    observedOffAt: status == RunStatus.observed
        ? sprinklerTimestamp(data['observedOffAt']) ?? endedAt
        : null,
    mode: _activationMode(data['type']),
    status: status,
    reason: _text(data['reason']),
    stopReason: _text(data['stopReason']),
    measurements: SprinklerMeasurements.fromFields(data),
    completionMeasurements: SprinklerMeasurements.fromFields({
      'ambientTemp': data['completionAmbientTemp'],
      'ambientHumidity': data['completionHumidity'],
      'pigBodyTemp': data['completionPigBodyTemp'],
    }),
    activationSampleAt: sprinklerTimestamp(data['activationSampleAt']),
    completionSampleAt: sprinklerTimestamp(data['completionSampleAt']),
  );
}

List<SprinklerRun> deduplicateRuns(Iterable<SprinklerRun> records) {
  final ordered = records.toList()
    ..sort((a, b) {
      final time = b.recordedAt.compareTo(a.recordedAt);
      return time != 0 ? time : a.id.compareTo(b.id);
    });
  final ids = <String>{};
  final operations = <(DateTime, DateTime, ActivationMode)>{};
  return [
    for (final run in ordered)
      if (ids.add(run.id) &&
          (run.startedAt == null ||
              run.completedAt == null ||
              operations.add((run.startedAt!, run.completedAt!, run.mode))))
        run,
  ];
}

// The existing device schedule and cloud notifications use Philippine time.
DateTime sprinklerFarmTime(DateTime utc) =>
    utc.toUtc().add(const Duration(hours: 8));

DateTime sprinklerFarmDayStart(DateTime now) {
  final farm = sprinklerFarmTime(now);
  return DateTime.utc(
    farm.year,
    farm.month,
    farm.day,
  ).subtract(const Duration(hours: 8));
}

({int count, Duration duration, bool durationIncomplete}) sprinklerDailyTotals(
  Iterable<SprinklerRun> runs,
  DateTime dayStart,
  DateTime now,
) {
  final nextDay = dayStart.add(const Duration(days: 1));
  var count = 0;
  var duration = Duration.zero;
  var incomplete = false;
  for (final run in runs) {
    if (run.status == RunStatus.observed) {
      final observed = run.observedOffAt;
      if (observed != null &&
          !observed.isBefore(dayStart) &&
          observed.isBefore(nextDay)) {
        count++;
        incomplete = true;
      }
      continue;
    }
    if (!run.appliedWater) continue;
    final start = run.startedAt;
    if (start == null) {
      if (!run.recordedAt.isBefore(dayStart) &&
          run.recordedAt.isBefore(nextDay)) {
        incomplete = true;
      }
      continue;
    }
    if (!start.isBefore(dayStart) && start.isBefore(nextDay)) count++;
    final end = run.status == RunStatus.inProgress
        ? now
        : run.completedAt ??
              (run.duration != null ? start.add(run.duration!) : null);
    if (end == null) {
      if (!start.isBefore(dayStart) && start.isBefore(nextDay)) {
        incomplete = true;
      }
      continue;
    }
    final overlapStart = start.isBefore(dayStart) ? dayStart : start;
    final overlapEnd = end.isAfter(nextDay) ? nextDay : end;
    if (overlapEnd.isAfter(overlapStart)) {
      duration += overlapEnd.difference(overlapStart);
    }
  }
  return (count: count, duration: duration, durationIncomplete: incomplete);
}
