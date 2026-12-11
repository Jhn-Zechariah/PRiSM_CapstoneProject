enum HeatRisk { normal, mild, moderate, severe }

enum SurfaceCondition { low, normal, elevated, high, veryHigh }

enum ActivationMode { manual, automatic, unknown }

enum RunStatus { completed, interrupted, failed, inProgress, observed, unknown }

enum AdviceAction {
  none,
  recovered,
  monitor,
  spray,
  spraying,
  wait,
  inspect,
  unavailable,
  previewDisabled,
}

class SprinklerPolicy {
  const SprinklerPolicy({
    required this.thi,
    required this.surfaceCelsius,
    required this.sprayMinutes,
    required this.reassessment,
    required this.sensorMaxAge,
  });

  factory SprinklerPolicy.fromJson(Map<String, dynamic> json) {
    return SprinklerPolicy(
      thi: Map<String, num>.unmodifiable(json['thi'] as Map),
      surfaceCelsius: Map<String, num>.unmodifiable(
        json['surfaceCelsius'] as Map,
      ),
      sprayMinutes: Map<String, int>.unmodifiable(json['sprayMinutes'] as Map),
      reassessment: Map<String, int>.unmodifiable(json['reassessment'] as Map),
      sensorMaxAge: Duration(seconds: json['sensorMaxAgeSeconds'] as int),
    );
  }

  final Map<String, num> thi;
  final Map<String, num> surfaceCelsius;
  final Map<String, int> sprayMinutes;
  final Map<String, int> reassessment;
  final Duration sensorMaxAge;

  double calculateThi(double temperature, double humidity) {
    final scaledTemperature = thi['temperatureScale']! * temperature;
    return (scaledTemperature + thi['temperatureOffset']!) -
        (thi['humidityBase']! - thi['humidityScale']! * humidity) *
            (scaledTemperature - thi['correctionOffset']!);
  }

  HeatRisk heatRisk(double value) {
    if (value >= thi['severe']!) return HeatRisk.severe;
    if (value >= thi['moderate']!) return HeatRisk.moderate;
    if (value >= thi['mild']!) return HeatRisk.mild;
    return HeatRisk.normal;
  }

  SurfaceCondition classifySurface(double temperature) {
    if (temperature >= surfaceCelsius['veryHigh']!) {
      return SurfaceCondition.veryHigh;
    }
    if (temperature >= surfaceCelsius['high']!) return SurfaceCondition.high;
    if (temperature >= surfaceCelsius['elevated']!) {
      return SurfaceCondition.elevated;
    }
    if (temperature >= surfaceCelsius['normal']!) {
      return SurfaceCondition.normal;
    }
    return SurfaceCondition.low;
  }

  bool isHighHumidity(double humidity) =>
      humidity >= reassessment['highHumidity']!;

  int intervalMinutes(double humidity) {
    if (isHighHumidity(humidity)) return reassessment['highMinutes']!;
    if (humidity >= reassessment['mediumHumidity']!) {
      return reassessment['mediumMinutes']!;
    }
    return reassessment['lowMinutes']!;
  }

  int get longestInterval => reassessment['highMinutes']!;
}

class SprinklerMeasurements {
  const SprinklerMeasurements({this.air, this.humidity, this.surface});

  factory SprinklerMeasurements.fromFields(Map<String, dynamic> fields) =>
      SprinklerMeasurements(
        air: sensorNumber(
          fields['ambientTemp'],
          min: -40,
          max: 80,
          valid: fields['ambientTempValid'],
        ),
        humidity: sensorNumber(
          fields['ambientHumidity'],
          min: 0,
          max: 100,
          valid: fields['ambientHumidityValid'],
        ),
        surface: sensorNumber(
          fields['pigBodyTemp'],
          min: 0,
          max: 80,
          valid: fields['pigBodyTempValid'],
        ),
      );

  final double? air;
  final double? humidity;
  final double? surface;

  bool get isComplete => air != null && humidity != null && surface != null;

  double? calculateThi(SprinklerPolicy policy) =>
      air != null && humidity != null
      ? policy.calculateThi(air!, humidity!)
      : null;

  static double? sensorNumber(
    Object? raw, {
    required double min,
    required double max,
    Object? valid,
  }) {
    if (valid != null && valid != true) return null;
    if (raw is! num || !raw.isFinite || raw < min || raw > max) return null;
    return raw.toDouble();
  }
}

class SprinklerTelemetry {
  const SprinklerTelemetry({
    required this.receivedAt,
    required this.sampledAt,
    required this.measurements,
    this.isRunning,
    this.reportsRunLogs = false,
    this.runId,
    this.startedAt,
    this.plannedEndAt,
    this.humidityPeak,
    this.humidityPeakAt,
    this.mode = ActivationMode.unknown,
    this.online = true,
    this.waterTooLow = false,
  });

  final DateTime receivedAt;
  final DateTime? sampledAt;
  final SprinklerMeasurements measurements;
  final bool? isRunning;
  final bool reportsRunLogs;
  final String? runId;
  final DateTime? startedAt;
  final DateTime? plannedEndAt;
  final double? humidityPeak;
  final DateTime? humidityPeakAt;
  final ActivationMode mode;
  final bool online;
  final bool waterTooLow;

  bool recent(DateTime now, Duration maxAge, DateTime? time) =>
      online &&
      time != null &&
      now.difference(time) <= maxAge &&
      time.difference(now) <= const Duration(seconds: 5);
}

class SprinklerRun {
  const SprinklerRun({
    required this.id,
    required this.recordedAt,
    required this.mode,
    required this.status,
    this.startedAt,
    this.completedAt,
    this.observedOffAt,
    this.duration,
    this.reason,
    this.stopReason,
    this.measurements = const SprinklerMeasurements(),
    this.completionMeasurements = const SprinklerMeasurements(),
    this.activationSampleAt,
    this.completionSampleAt,
  });

  final String id;
  final DateTime recordedAt;
  final ActivationMode mode;
  final RunStatus status;
  final DateTime? startedAt;
  final DateTime? completedAt;
  final DateTime? observedOffAt;
  final Duration? duration;
  final String? reason;
  final String? stopReason;
  final SprinklerMeasurements measurements;
  final SprinklerMeasurements completionMeasurements;
  final DateTime? activationSampleAt;
  final DateTime? completionSampleAt;

  bool get appliedWater =>
      status == RunStatus.completed ||
      status == RunStatus.interrupted ||
      status == RunStatus.inProgress;
}

class DryingCycle {
  const DryingCycle({
    this.runId,
    this.completedAt,
    this.observedOffAt,
    this.intervalMinutes,
    this.reassessAt,
    this.pendingRunId,
    this.unloggedAt,
  });

  final String? runId;
  final DateTime? completedAt;
  final DateTime? observedOffAt;
  final int? intervalMinutes;
  final DateTime? reassessAt;
  final String? pendingRunId;
  final DateTime? unloggedAt;

  DateTime? get dryingStartedAt => completedAt ?? observedOffAt;

  bool get isPending => pendingRunId != null || unloggedAt != null;
}

class SprinklerAdvice {
  const SprinklerAdvice({
    required this.action,
    required this.condition,
    required this.title,
    required this.reason,
    required this.measurements,
    this.thi,
    this.risk,
    this.surface,
    this.intervalMinutes,
    this.reassessAt,
    this.lastCompletion,
    this.lastStopObserved = false,
    this.legacyTelemetry = false,
    this.waitRemaining,
    this.runRemaining,
    this.isRunning = false,
    this.minimumSprayMinutes,
    this.maximumSprayMinutes,
    this.inspectionWarning,
  });

  final AdviceAction action;
  final String condition;
  final String title;
  final String reason;
  final SprinklerMeasurements measurements;
  final double? thi;
  final HeatRisk? risk;
  final SurfaceCondition? surface;
  final int? intervalMinutes;
  final DateTime? reassessAt;
  final DateTime? lastCompletion;
  final bool lastStopObserved;
  final bool legacyTelemetry;
  final Duration? waitRemaining;
  final Duration? runRemaining;
  final bool isRunning;
  final int? minimumSprayMinutes;
  final int? maximumSprayMinutes;
  final String? inspectionWarning;
}

SprinklerAdvice evaluateSprinkler({
  required SprinklerPolicy policy,
  required DateTime now,
  required SprinklerTelemetry? telemetry,
  required DryingCycle cycle,
  required SprinklerRun? latestWetRun,
  required bool historyIsCurrent,
  required bool awaitingObservedRun,
  bool guidanceEnabled = true,
}) {
  final statusFresh =
      telemetry?.recent(now, policy.sensorMaxAge, telemetry.receivedAt) == true;
  final sampleFresh =
      telemetry?.recent(now, policy.sensorMaxAge, telemetry.sampledAt) == true;
  final readings = sampleFresh
      ? telemetry!.measurements
      : const SprinklerMeasurements();
  final thi = guidanceEnabled ? readings.calculateThi(policy) : null;
  final risk = thi == null ? null : policy.heatRisk(thi);
  final surface = guidanceEnabled && readings.surface != null
      ? policy.classifySurface(readings.surface!)
      : null;
  final humidity = readings.humidity;
  final highHumidity = humidity != null && policy.isHighHumidity(humidity);
  final nextInterval = !guidanceEnabled || humidity == null
      ? null
      : policy.intervalMinutes(humidity);
  final latestIsDifferent = latestWetRun != null && latestWetRun.id != cycle.runId;
  final observedOffAt = latestIsDifferent
      ? latestWetRun.observedOffAt
      : cycle.observedOffAt;
  final lastCompletion = latestIsDifferent
      ? latestWetRun.completedAt ?? observedOffAt
      : cycle.dryingStartedAt;
  final matchesLatest =
      (latestWetRun == null || latestWetRun.id == cycle.runId) &&
      (telemetry?.runId == null || telemetry?.runId == cycle.runId);
  final runPending = cycle.isPending || awaitingObservedRun || !matchesLatest;
  final deadline = runPending || !guidanceEnabled ? null : cycle.reassessAt;
  final interval = runPending || !guidanceEnabled
      ? null
      : cycle.intervalMinutes;

  // Treat a fresh local increase as a hold immediately while the shared
  // Firestore deadline catches up. Only the shared deadline can authorize drying.
  final completedAt = cycle.dryingStartedAt;
  final longestDeadline = completedAt?.add(
    Duration(minutes: policy.longestInterval),
  );
  final peakAt = telemetry?.humidityPeakAt;
  final peak = telemetry?.humidityPeak;
  final peakMinutes =
      statusFresh &&
          peak != null &&
          peakAt != null &&
          telemetry?.runId == cycle.runId &&
          completedAt != null &&
          longestDeadline != null &&
          !peakAt.isBefore(completedAt.subtract(const Duration(seconds: 5))) &&
          !peakAt.isAfter(longestDeadline) &&
          !peakAt.isAfter(now.add(const Duration(seconds: 5)))
      ? policy.intervalMinutes(peak)
      : 0;
  final currentMinutes =
      longestDeadline != null && now.isBefore(longestDeadline)
      ? nextInterval ?? 0
      : 0;
  final longerInterval = peakMinutes > currentMinutes
      ? peakMinutes
      : currentMinutes;
  final extended =
      deadline != null &&
      completedAt != null &&
      interval != null &&
      longerInterval > interval;
  final displayedInterval = extended ? longerInterval : interval;
  final displayedDeadline = extended
      ? completedAt.add(Duration(minutes: longerInterval))
      : deadline;
  final waiting = displayedDeadline != null && displayedDeadline.isAfter(now)
      ? displayedDeadline.difference(now)
      : null;
  final isRunning = statusFresh && telemetry?.isRunning == true;
  final runEnd = telemetry?.plannedEndAt;
  final runningRemaining = isRunning && runEnd != null && runEnd.isAfter(now)
      ? runEnd.difference(now)
      : null;

  final condition = switch (risk) {
    null => 'Data Unavailable',
    HeatRisk.normal => 'Normal',
    _ when highHumidity => 'Hot and Humid',
    HeatRisk.mild => 'Warm Environment',
    HeatRisk.moderate || HeatRisk.severe => 'Hot Environment',
  };

  final inspectionWarning = risk == HeatRisk.severe
      ? 'Check the pigs promptly. Seek animal health assistance if they show signs of distress.'
      : null;

  SprinklerAdvice advice(
    AdviceAction action,
    String title,
    String reason, {
    String? conditionOverride,
    int? minimum,
    int? maximum,
  }) => SprinklerAdvice(
    action: action,
    condition: conditionOverride ?? condition,
    title: title,
    reason: reason,
    measurements: readings,
    thi: thi,
    risk: risk,
    surface: surface,
    lastCompletion: lastCompletion,
    lastStopObserved: observedOffAt != null,
    legacyTelemetry: telemetry != null && !telemetry.reportsRunLogs && telemetry.runId == null,
    intervalMinutes: isRunning
        ? nextInterval
        : displayedInterval ?? (runPending ? null : nextInterval),
    reassessAt: displayedDeadline,
    waitRemaining: waiting,
    runRemaining: runningRemaining,
    isRunning: isRunning,
    minimumSprayMinutes: minimum,
    maximumSprayMinutes: maximum,
    inspectionWarning: action == AdviceAction.inspect ? null : inspectionWarning,
  );

  if (surface == SurfaceCondition.low ||
      surface == SurfaceCondition.veryHigh ||
      (risk == HeatRisk.normal && surface == SurfaceCondition.high)) {
    return advice(
      AdviceAction.inspect,
      'Check Your Pig',
      'Verify the unusual surface reading and inspect your pig. Seek animal health assistance if it shows signs of distress.',
      conditionOverride: 'Unusual Surface Temperature',
    );
  }
  if (isRunning) {
    return advice(
      AdviceAction.spraying,
      'Sprinkling in Progress',
      'The controller reports that the sprinkler is running.',
      conditionOverride: risk == null ? 'Sprinkler Running' : null,
    );
  }
  if (!guidanceEnabled) {
    return advice(
      AdviceAction.previewDisabled,
      'Guidance Preview Unavailable',
      'Sprinkler recommendations are available in evaluation builds.',
      conditionOverride: 'Evaluation Feature',
    );
  }
  if (!readings.isComplete) {
    return advice(
      AdviceAction.unavailable,
      'Unable to Assess Conditions',
      'Check the sensor or device connection for current readings.',
      conditionOverride: 'Data Unavailable',
    );
  }
  if (!statusFresh || telemetry?.isRunning != false) {
    return advice(
      AdviceAction.unavailable,
      'Unable to Assess Conditions',
      'The sprinkler’s current status is unavailable. Check the controller.',
      conditionOverride: 'Data Unavailable',
    );
  }

  final recommendSprinkling = switch ((risk!, surface!)) {
    (
      HeatRisk.mild || HeatRisk.moderate || HeatRisk.severe,
      SurfaceCondition.elevated || SurfaceCondition.high,
    ) => true,
    _ => false,
  };
  if (recommendSprinkling) {
    if (runPending || (cycle.runId != null && displayedDeadline == null)) {
      return advice(
        AdviceAction.unavailable,
        'Check Last Sprinkling',
        'The sprinkler’s stop time is unavailable. Check the sprinkler and the pig before considering more cooling.',
      );
    }
    if (waiting != null) {
      return advice(
        AdviceAction.wait,
        'Reassess After',
        'Allow the pig to dry before considering another cooling cycle.',
      );
    }
    if (!historyIsCurrent || extended) {
      return advice(
        AdviceAction.unavailable,
        'Unable to Assess Conditions',
        'Current sprinkler history is unavailable. Check the device and its connection before sprinkling again.',
        conditionOverride: 'Data Unavailable',
      );
    }
    if (telemetry?.waterTooLow == true) {
      return advice(
        AdviceAction.monitor,
        'Check Water Supply',
        'The water level is too low to start the sprinkler. Check the tank and monitor your pig.',
      );
    }
    if (!highHumidity) {
      final short = policy.sprayMinutes['short']!;
      final long = risk != HeatRisk.mild && surface == SurfaceCondition.high
          ? policy.sprayMinutes['long']!
          : short;
      return advice(
        AdviceAction.spray,
        'Sprinkling Recommended',
        'The current readings support a short cooling cycle. Use the suggested duration when the pigs are dry.',
        minimum: short,
        maximum: long,
      );
    }
  }

  if (risk == HeatRisk.normal && surface == SurfaceCondition.normal) {
    final recovered =
        !runPending &&
        lastCompletion != null &&
        now.difference(lastCompletion) <=
            Duration(minutes: policy.longestInterval);
    return advice(
      recovered ? AdviceAction.recovered : AdviceAction.none,
      recovered ? 'No Additional Sprinkling Needed' : 'No Sprinkling Needed',
      recovered
          ? 'Current readings are in the normal range. Continue monitoring.'
          : 'Current conditions do not require additional cooling.',
      conditionOverride: recovered ? 'Recovered' : null,
    );
  }
  return advice(
    AdviceAction.monitor,
    'Continue Monitoring',
    risk == HeatRisk.normal
        ? 'Keep the sprinkler off for now. Verify the surface reading and watch the pigs for discomfort.'
        : highHumidity
        ? 'Keep the sprinkler off for now. High humidity can slow drying. If heat risk rises, sprinkling may be needed.'
        : 'Keep the sprinkler off for now and recheck conditions. If heat risk rises, sprinkling may be needed.',
  );
}
