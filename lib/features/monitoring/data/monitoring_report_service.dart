import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:prism_app/features/monitoring/data/monitoring_history_store.dart';
import 'package:prism_app/features/monitoring/data/sensor_database.dart';
import 'package:prism_app/features/monitoring/data/today_readings_store.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_error_text.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_time.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_controller.dart';

class RawReportReading {
  const RawReportReading(this.timestamp, this.data);

  final DateTime timestamp;
  final Map<String, dynamic> data;
}

class SprinklerRunsForReport {
  const SprinklerRunsForReport({required this.runs, this.fromCache = false});

  final List<SprinklerRun> runs;
  final bool fromCache;
}

typedef ReportHourlyLoader =
    Future<HourlySummaries> Function(DateTime start, DateTime end);
typedef ReportRawLoader =
    Future<List<RawReportReading>> Function(DateTime start, DateTime end);
typedef ReportSprinklerLoader =
    Future<SprinklerRunsForReport> Function(DateTime start, DateTime end);

/// Builds a real-data monitoring report from hourly summaries, raw readings
/// and sprinkler history. Loaders can be injected for tests.
class MonitoringReportService {
  MonitoringReportService({
    this.controller,
    ReportHourlyLoader? hourlyLoader,
    ReportRawLoader? rawLoader,
    ReportSprinklerLoader? sprinklerLoader,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       _sprinklerInjected = sprinklerLoader != null {
    _hourlyLoader = hourlyLoader ?? MonitoringHistoryStore.hourly;
    _rawLoader = rawLoader ?? _loadRawDefault;
    _sprinklerLoader = sprinklerLoader ?? _loadSprinklerDefault;
  }

  final SprinklerController? controller;
  final DateTime Function() _clock;
  final bool _sprinklerInjected;
  late final ReportHourlyLoader _hourlyLoader;
  late final ReportRawLoader _rawLoader;
  late final ReportSprinklerLoader _sprinklerLoader;

  bool get sprinklerAvailable => controller != null || _sprinklerInjected;

  Future<MonitoringReport> build(ReportRange range) async {
    final now = _clock();
    final effectiveEnd = range.endExclusive.isAfter(now)
        ? now
        : range.endExclusive;
    final bucketSize =
        effectiveEnd.difference(range.start) > const Duration(hours: 48)
        ? const Duration(days: 1)
        : const Duration(hours: 1);

    final builder = _ReportBuilder(
      range: range,
      effectiveEnd: effectiveEnd,
      bucketSize: bucketSize,
    );

    final sprinklerFuture = _loadSprinkler(
      range.start,
      effectiveEnd.isAfter(range.start) ? effectiveEnd : range.start,
      now,
    );

    if (effectiveEnd.isAfter(range.start)) {
      final todayMidnight = monitoringFarmDayStart(now);
      if (!range.start.isBefore(todayMidnight)) {
        // Today's readings are still raw; never wait for hourly summaries.
        await _loadRaw(builder, range.start, effectiveEnd);
      } else {
        final pastEnd = effectiveEnd.isBefore(todayMidnight)
            ? effectiveEnd
            : todayMidnight;
        if (pastEnd.isAfter(range.start)) {
          await _loadPastWindow(
            builder,
            range.start,
            pastEnd,
            totalDuration: effectiveEnd.difference(range.start),
          );
        }
        if (effectiveEnd.isAfter(todayMidnight)) {
          await _loadRaw(builder, todayMidnight, effectiveEnd);
        }
      }
    }

    final sprinklerOutcome = await sprinklerFuture;

    return MonitoringReport(
      range: range,
      generatedAt: now,
      bucketSize: bucketSize,
      buckets: builder.buckets(),
      pigTemp: builder.summary(_SensorSpec.pigTemp),
      humidity: builder.summary(_SensorSpec.humidity),
      airTemp: builder.summary(_SensorSpec.airTemp),
      coverage: builder.coverage(),
      sprinklerAvailable: sprinklerAvailable,
      sprinkler: sprinklerOutcome.summary,
      sprinklerError: sprinklerOutcome.error,
    );
  }

  Future<void> _loadPastWindow(
    _ReportBuilder builder,
    DateTime start,
    DateTime end, {
    required Duration totalDuration,
  }) async {
    if (!end.isAfter(start)) return;

    final firstFullHour = _ceilHour(start);
    final lastFullEnd = _floorHour(end);

    if (!firstFullHour.isBefore(lastFullEnd)) {
      await _loadRaw(builder, start, end);
      return;
    }

    if (start.isBefore(firstFullHour)) {
      await _loadRaw(builder, start, firstFullHour);
    }

    final summaries = await _hourlyLoader(firstFullHour, lastFullEnd);
    final allowRawFallback = totalDuration < const Duration(hours: 6);

    var hour = firstFullHour;
    while (hour.isBefore(lastFullEnd)) {
      final next = _nextHour(hour);
      final summary = summaries[hour.millisecondsSinceEpoch];
      final usedHourly = builder.addHourlySummary(hour, summary);
      if (!usedHourly) {
        if (allowRawFallback) {
          final segmentEnd = next.isAfter(end) ? end : next;
          await _loadRaw(builder, hour, segmentEnd);
        } else {
          builder.recordMissingHour();
        }
      }
      hour = next;
    }

    if (lastFullEnd.isBefore(end)) {
      await _loadRaw(builder, lastFullEnd, end);
    }
  }

  Future<void> _loadRaw(
    _ReportBuilder builder,
    DateTime start,
    DateTime end,
  ) async {
    if (!end.isAfter(start)) return;
    final readings = await _rawLoader(start, end);
    builder.rawSegmentsLoaded++;
    for (final reading in readings) {
      if (reading.timestamp.isBefore(start) ||
          !reading.timestamp.isBefore(end)) {
        continue;
      }
      builder.addRawReading(reading);
    }
  }

  Future<_SprinklerOutcome> _loadSprinkler(
    DateTime start,
    DateTime end,
    DateTime now,
  ) async {
    if (!sprinklerAvailable) return const _SprinklerOutcome();
    try {
      final loaded = await _sprinklerLoader(start, end);
      return _SprinklerOutcome(
        summary: buildSprinklerReportSummary(
          loaded.runs,
          rangeStart: start,
          rangeEndExclusive: end,
          now: now,
          fromCache: loaded.fromCache,
        ),
      );
    } catch (error) {
      debugPrint('[Reports] sprinkler history failed: $error');
      return _SprinklerOutcome(error: _sprinklerErrorText(error));
    }
  }

  static String _sprinklerErrorText(Object error) =>
      describeSprinklerLoadError(error);

  Future<List<RawReportReading>> _loadRawDefault(
    DateTime start,
    DateTime end,
  ) => loadRawReportReadings(start, end, now: _clock());

  Future<SprinklerRunsForReport> _loadSprinklerDefault(
    DateTime start,
    DateTime end,
  ) async {
    final activeController = controller;
    if (activeController == null) {
      throw StateError('Sprinkler history is not available for this account.');
    }
    final result = await activeController.repository
        .watchRuns(from: start, until: end, limit: null)
        .firstWhere((r) => r.value != null)
        .timeout(const Duration(seconds: 15));
    return SprinklerRunsForReport(
      runs: result.value ?? const [],
      fromCache: result.fromCache,
    );
  }
}

class _SprinklerOutcome {
  const _SprinklerOutcome({this.summary, this.error});

  final SprinklerReportSummary? summary;
  final String? error;
}

DateTime? _timestampOf(Object? value) => switch (value) {
  Timestamp ts => ts.toDate(),
  DateTime dt => dt,
  _ => null,
};

/// Loads raw sensor readings in [start, endExclusive), using recent readings
/// for today and paginated history for completed days. Shared by Reports and
/// Analytics so partial hours and today's readings are counted identically.
Future<List<RawReportReading>> loadRawReportReadings(
  DateTime start,
  DateTime end, {
  required DateTime now,
}) async {
  final todayMidnight = monitoringFarmDayStart(now);
  final out = <RawReportReading>[];

  if (start.isBefore(todayMidnight)) {
    final pastEnd = end.isBefore(todayMidnight) ? end : todayMidnight;
    if (pastEnd.isAfter(start)) {
      out.addAll(await _loadRawHistory(start, pastEnd));
    }
  }

  if (end.isAfter(todayMidnight)) {
    final todayStart = start.isAfter(todayMidnight) ? start : todayMidnight;
    final todayEnd = end.isAfter(now) ? now : end;
    if (todayEnd.isAfter(todayStart)) {
      final readings = await TodayReadingsStore.readingsAfter(
        todayStart.subtract(const Duration(milliseconds: 1)),
      );
      for (final reading in readings) {
        if (reading.ts.isBefore(todayStart)) continue;
        if (!reading.ts.isBefore(todayEnd)) break;
        out.add(RawReportReading(reading.ts, reading.data));
      }
    }
  }

  out.sort((a, b) => a.timestamp.compareTo(b.timestamp));
  return out;
}

Future<List<RawReportReading>> _loadRawHistory(
  DateTime start,
  DateTime endExclusive,
) async {
  final out = <RawReportReading>[];
  var cursor = start.subtract(const Duration(milliseconds: 1));
  final through = endExclusive.subtract(const Duration(milliseconds: 1));

  while (true) {
    final page = await sensorHistoryPage(cursor, through, limit: 1000);
    if (page.isEmpty) break;

    DateTime? lastTimestamp;
    for (final data in page) {
      final timestamp = _timestampOf(data['timestamp']);
      if (timestamp == null) continue;
      out.add(RawReportReading(timestamp, data));
      lastTimestamp = timestamp;
    }

    if (page.length < 1000 || lastTimestamp == null) break;
    if (!lastTimestamp.isAfter(cursor)) break;
    cursor = lastTimestamp;
    if (!cursor.isBefore(through)) break;
  }
  return out;
}

DateTime _floorHour(DateTime time) => monitoringFloorHour(time);

DateTime _ceilHour(DateTime time) => monitoringCeilHour(time);

DateTime _nextHour(DateTime hour) => hour.add(const Duration(hours: 1));

/// Midnight-to-midnight buckets for multi-day ranges use Philippine farm days;
/// shorter ranges use clock hours. Bucket starts are UTC instants so ordering
/// and comparisons are independent of the device timezone.
DateTime _bucketStart(DateTime timestamp, Duration bucketSize) =>
    monitoringBucketStart(timestamp, bucketSize);

class _HourlyValues {
  const _HourlyValues(this.min, this.max, this.sum, this.count);

  final double min;
  final double max;
  final double sum;
  final int count;
}

class _SensorSpec {
  const _SensorSpec({
    required this.rawKey,
    required this.validKey,
    required this.minKey,
    required this.maxKey,
    required this.sumKey,
    required this.countKey,
    required this.accepts,
  });

  final String rawKey;
  final String validKey;
  final String minKey;
  final String maxKey;
  final String sumKey;
  final String countKey;
  final bool Function(double value) accepts;

  double? readRaw(Map<String, dynamic> data) {
    if (data[validKey] == false) return null;
    final raw = data[rawKey];
    if (raw is! num) return null;
    final value = raw.toDouble();
    if (!value.isFinite || !accepts(value)) return null;
    return value;
  }

  _HourlyValues? readHourly(Map<String, dynamic>? data) {
    if (data == null) return null;
    final min = (data[minKey] as num?)?.toDouble();
    final max = (data[maxKey] as num?)?.toDouble();
    final sum = (data[sumKey] as num?)?.toDouble();
    final count = (data[countKey] as num?)?.toInt() ?? 0;
    if (min == null || max == null || sum == null || count <= 0) return null;
    if (!min.isFinite || !max.isFinite || !sum.isFinite || max < min) {
      return null;
    }
    if (!accepts(min) || !accepts(max)) return null;
    return _HourlyValues(min, max, sum, count);
  }

  static final pigTemp = _SensorSpec(
    rawKey: 'pigBodyTemp',
    validKey: 'pigBodyTempValid',
    minKey: 'min',
    maxKey: 'max',
    sumKey: 'sum',
    countKey: 'count',
    accepts: (value) => value >= 0 && value <= 80,
  );

  static final humidity = _SensorSpec(
    rawKey: 'ambientHumidity',
    validKey: 'ambientHumidityValid',
    minKey: 'humMin',
    maxKey: 'humMax',
    sumKey: 'humSum',
    countKey: 'humCount',
    accepts: (value) => value > 0 && value <= 100,
  );

  static final airTemp = _SensorSpec(
    rawKey: 'ambientTemp',
    validKey: 'ambientTempValid',
    minKey: 'tempMin',
    maxKey: 'tempMax',
    sumKey: 'tempSum',
    countKey: 'tempCount',
    accepts: (value) => value > -40 && value < 80,
  );
}

class _BucketAccumulator {
  _BucketAccumulator(this.start)
    : pigTemp = MetricAccumulator(),
      humidity = MetricAccumulator(),
      airTemp = MetricAccumulator();

  final DateTime start;
  final MetricAccumulator pigTemp;
  final MetricAccumulator humidity;
  final MetricAccumulator airTemp;

  MetricAccumulator _for(_SensorSpec spec) =>
      identical(spec, _SensorSpec.pigTemp)
      ? pigTemp
      : identical(spec, _SensorSpec.humidity)
      ? humidity
      : airTemp;

  ReportBucket snapshot() => ReportBucket(
    start: start,
    pigTemp: pigTemp.snapshot(),
    humidity: humidity.snapshot(),
    airTemp: airTemp.snapshot(),
  );
}

class _ReportBuilder {
  _ReportBuilder({
    required this.range,
    required this.effectiveEnd,
    required this.bucketSize,
  }) : _midpoint = range.start.add(
         Duration(
           microseconds:
               effectiveEnd.difference(range.start).inMicroseconds ~/ 2,
         ),
       );

  final ReportRange range;
  final DateTime effectiveEnd;
  final Duration bucketSize;
  final DateTime _midpoint;

  final _overall = <_SensorSpec, MetricAccumulator>{
    _SensorSpec.pigTemp: MetricAccumulator(),
    _SensorSpec.humidity: MetricAccumulator(),
    _SensorSpec.airTemp: MetricAccumulator(),
  };
  final _firstHalf = <_SensorSpec, MetricAccumulator>{
    _SensorSpec.pigTemp: MetricAccumulator(),
    _SensorSpec.humidity: MetricAccumulator(),
    _SensorSpec.airTemp: MetricAccumulator(),
  };
  final _secondHalf = <_SensorSpec, MetricAccumulator>{
    _SensorSpec.pigTemp: MetricAccumulator(),
    _SensorSpec.humidity: MetricAccumulator(),
    _SensorSpec.airTemp: MetricAccumulator(),
  };
  final _buckets = <int, _BucketAccumulator>{};

  int hourlyHoursUsed = 0;
  int rawReadingsUsed = 0;
  int rawSegmentsLoaded = 0;
  int missingHours = 0;

  void addRawReading(RawReportReading reading) {
    final timestamp = reading.timestamp;
    if (timestamp.isBefore(range.start) || !timestamp.isBefore(effectiveEnd)) {
      return;
    }
    var anyValid = false;
    for (final spec in [
      _SensorSpec.pigTemp,
      _SensorSpec.humidity,
      _SensorSpec.airTemp,
    ]) {
      final value = spec.readRaw(reading.data);
      if (value == null) continue;
      anyValid = true;
      _addSample(spec, timestamp, value, value, value, 1);
    }
    if (anyValid) rawReadingsUsed++;
  }

  bool addHourlySummary(DateTime hourStart, Map<String, dynamic>? summary) {
    if (summary == null) return false;
    final timestamp = hourStart.add(const Duration(minutes: 30));
    var anyValid = false;
    for (final spec in [
      _SensorSpec.pigTemp,
      _SensorSpec.humidity,
      _SensorSpec.airTemp,
    ]) {
      final values = spec.readHourly(summary);
      if (values == null) continue;
      anyValid = true;
      _addSample(
        spec,
        timestamp,
        values.min,
        values.max,
        values.sum,
        values.count,
      );
    }
    if (anyValid) hourlyHoursUsed++;
    return anyValid;
  }

  void recordMissingHour() {
    missingHours++;
  }

  void _addSample(
    _SensorSpec spec,
    DateTime timestamp,
    double minValue,
    double maxValue,
    double sum,
    int count,
  ) {
    _overall[spec]!.add(
      minValue: minValue,
      maxValue: maxValue,
      sum: sum,
      count: count,
    );
    final half = timestamp.isBefore(_midpoint) ? _firstHalf : _secondHalf;
    half[spec]!.add(
      minValue: minValue,
      maxValue: maxValue,
      sum: sum,
      count: count,
    );
    final bucketStart = _bucketStart(timestamp, bucketSize);
    final bucket = _buckets.putIfAbsent(
      bucketStart.millisecondsSinceEpoch,
      () => _BucketAccumulator(bucketStart),
    );
    bucket
        ._for(spec)
        .add(minValue: minValue, maxValue: maxValue, sum: sum, count: count);
  }

  MetricSummary summary(_SensorSpec spec) => MetricSummary(
    overall: _overall[spec]!.snapshot(),
    firstHalf: _firstHalf[spec]!.snapshot(),
    secondHalf: _secondHalf[spec]!.snapshot(),
  );

  List<ReportBucket> buckets() {
    final values = _buckets.values.map((bucket) => bucket.snapshot()).toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    return List.unmodifiable(values);
  }

  ReportCoverage coverage() => ReportCoverage(
    hourlyHoursUsed: hourlyHoursUsed,
    rawReadingsUsed: rawReadingsUsed,
    rawSegmentsLoaded: rawSegmentsLoaded,
    missingHours: missingHours,
  );
}
