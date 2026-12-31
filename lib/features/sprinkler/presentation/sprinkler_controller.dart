import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/sprinkler_repository.dart';
import '../domain/sprinkler_recommendation.dart';

class SprinklerController extends ChangeNotifier {
  SprinklerController({
    required this.repository,
    required this.readTelemetry,
    required this.telemetryUpdates,
  }) {
    telemetryUpdates.addListener(_refresh);
    _clock = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
    _loadPolicy();
    retry();
  }

  static const guidanceEnabled = bool.fromEnvironment(
    'PRISM_PREVIEW_SPRINKLER_GUIDANCE',
    defaultValue: !kReleaseMode,
  );

  final SprinklerRepository repository;
  final SprinklerTelemetry? Function() readTelemetry;
  final Listenable telemetryUpdates;
  StreamSubscription<SprinklerRead<DryingCycle>>? _cycleSubscription;
  StreamSubscription<SprinklerRead<List<SprinklerRun>>>? _recentSubscription;
  late final Timer _clock;

  SprinklerPolicy? policy;
  SprinklerAdvice? advice;
  DryingCycle cycle = const DryingCycle();
  SprinklerRun? _latestWet;
  SprinklerRun? _latestStartedRun;
  SprinklerRun? get latestStartedRun => isActive ? _latestStartedRun : null;
  SprinklerRun? activeRun;
  DateTime? _legacyObservedOnAt;
  String? _cycleBeforeLegacyActivation;
  bool _cycleCurrent = false;
  bool _recentCurrent = false;
  bool cycleOffline = false;
  bool cycleError = false;
  bool policyError = false;
  bool _disposed = false;
  int _subscriptionVersion = 0;

  bool get historyIsCurrent => _cycleCurrent && _recentCurrent;
  bool get isActive => !_disposed && repository.isCurrentAccount;

  /// Fallback when the bundled policy has not loaded yet. Matches
  /// `sensorMaxAgeSeconds` in `functions/sprinkler_policy.json`.
  static const Duration _fallbackSensorMaxAge = Duration(seconds: 30);
  static bool _loadingPolicy = false;

  /// The newest telemetry reading, but only when it reports a current device
  /// state inside the existing freshness window. Null means the hardware state
  /// has not been confirmed recently.
  SprinklerTelemetry? get freshTelemetry {
    final telemetry = readTelemetry();
    if (telemetry == null) return null;
    final now = DateTime.now().toUtc();
    final maxAge = policy?.sensorMaxAge ?? _fallbackSensorMaxAge;
    return telemetry.recent(now, maxAge, telemetry.receivedAt)
        ? telemetry
        : null;
  }

  /// The known elapsed drying time at the moment a manual start is requested.
  Duration? get activeDryingElapsed {
    if (!isActive) return null;
    final deadline = advice?.reassessAt;
    final stoppedAt = advice?.lastCompletion;
    final now = DateTime.now().toUtc();
    if (deadline == null || stoppedAt == null || !deadline.isAfter(now)) {
      return null;
    }
    final elapsed = now.difference(stoppedAt);
    return elapsed.isNegative ? Duration.zero : elapsed;
  }

  Future<void> _loadPolicy() async {
    if (_loadingPolicy) return;
    _loadingPolicy = true;
    policyError = false;
    notifyListeners();
    try {
      final raw = await rootBundle.loadString(
        'functions/sprinkler_policy.json',
      );
      policy = SprinklerPolicy.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (error) {
      debugPrint('Could not load sprinkler guidance settings: $error');
      policyError = true;
    } finally {
      _loadingPolicy = false;
    }
    _refresh();
  }

  void retry() {
    if (!isActive) return;
    if (policy == null) unawaited(_loadPolicy());
    final version = ++_subscriptionVersion;
    _cycleSubscription?.cancel();
    _recentSubscription?.cancel();
    _cycleCurrent = false;
    _recentCurrent = false;
    cycleError = false;
    cycleOffline = false;

    _cycleSubscription = repository.watchCycle().listen(
      (snapshot) {
        if (!isActive || version != _subscriptionVersion) return;
        cycle = snapshot.value ?? const DryingCycle();
        _cycleCurrent = !snapshot.fromCache && snapshot.value != null;
        cycleOffline = snapshot.fromCache;
        cycleError = false;
        _refresh();
      },
      onError: (Object error) {
        if (!isActive || version != _subscriptionVersion) return;
        debugPrint('Could not read sprinkler reassessment: $error');
        _cycleCurrent = false;
        cycleError = true;
        cycle = const DryingCycle();
        _refresh();
      },
    );
    _recentSubscription = repository
        .watchRuns(limit: 30)
        .listen(
          (snapshot) {
            if (!isActive || version != _subscriptionVersion) return;
            _recentCurrent = !snapshot.fromCache && snapshot.value != null;
            _latestStartedRun = snapshot.value?.where((run) => run.startedAt != null &&
                (run.appliedWater || run.status == RunStatus.observed)).firstOrNull;
            _latestWet = snapshot.value
                ?.where((run) => run.appliedWater || run.status == RunStatus.observed)
                .firstOrNull;
            _refresh();
          },
          onError: (Object error) {
            if (!isActive || version != _subscriptionVersion) return;
            debugPrint('Could not read latest sprinkler operations: $error');
            _recentCurrent = false;
            _latestWet = null;
            _latestStartedRun = null;
            _refresh();
          },
        );
    _refresh();
  }

  void _refresh() {
    if (!isActive) return;
    final settings = policy;
    if (settings != null) {
      final now = DateTime.now().toUtc();
      final telemetry = readTelemetry();
      final isRunning =
          telemetry?.isRunning == true &&
          telemetry!.recent(now, settings.sensorMaxAge, telemetry.receivedAt);

      if (isRunning && !telemetry.reportsRunLogs && telemetry.runId == null && _legacyObservedOnAt == null) {
        _legacyObservedOnAt = telemetry.receivedAt;
        _cycleBeforeLegacyActivation = cycle.runId;
      }
      final observed = _legacyObservedOnAt;
      final end = cycle.dryingStartedAt;
      if (!isRunning &&
          observed != null &&
          end != null &&
          cycle.runId != _cycleBeforeLegacyActivation &&
          !end.add(const Duration(seconds: 5)).isBefore(observed)) {
        _legacyObservedOnAt = null;
        _cycleBeforeLegacyActivation = null;
      }

      final startedAt = telemetry?.startedAt;
      activeRun = isRunning
          ? SprinklerRun(
              id: telemetry.runId ?? 'active',
              recordedAt: startedAt ?? telemetry.receivedAt,
              startedAt: startedAt,
              mode: telemetry.mode,
              status: RunStatus.inProgress,
            )
          : null;
      advice = evaluateSprinkler(
        policy: settings,
        now: now,
        telemetry: telemetry,
        cycle: cycle,
        latestWetRun: _latestWet,
        historyIsCurrent: historyIsCurrent,
        awaitingObservedRun: _legacyObservedOnAt != null,
        guidanceEnabled: guidanceEnabled,
      );
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _clock.cancel();
    telemetryUpdates.removeListener(_refresh);
    _cycleSubscription?.cancel();
    _recentSubscription?.cancel();
    super.dispose();
  }
}
