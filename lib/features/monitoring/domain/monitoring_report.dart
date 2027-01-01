import 'package:prism_app/features/monitoring/domain/monitoring_thresholds.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_time.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_labels.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';

/// Quick ranges offered by the Reports screen and the temperature report.
enum ReportPreset { today, last7Days, last30Days, custom }

/// Inclusive start and exclusive end for a monitoring report.
///
/// All presets use Philippine Time calendar boundaries and end at [now].
/// "Today" is the current Philippine day; "7 days" and "30 days" are rolling
/// day windows that include today. Custom ranges are selected by exact
/// start/end times and are clamped to [now].
class ReportRange {
  const ReportRange({
    required this.preset,
    required this.start,
    required this.endExclusive,
    this.endIsNow = false,
  });

  final ReportPreset preset;
  final DateTime start;
  final DateTime endExclusive;
  final bool endIsNow;

  Duration get duration => endExclusive.difference(start);

  /// End shown in the UI and exports. [endExclusive] is kept internally as the
  /// exclusive cutoff; displays use the same end time everywhere so the
  /// banner, report period, CSV and PDF never disagree by one millisecond.
  DateTime get displayEnd => endExclusive;

  static DateTime _startOfDay(DateTime day) =>
      monitoringFarmDateTime(day.year, day.month, day.day);

  static DateTime _farmStartOfDay(DateTime now) =>
      monitoringFarmDayStart(now);

  static ReportRange today(DateTime now) => ReportRange(
    preset: ReportPreset.today,
    start: _farmStartOfDay(now),
    endExclusive: now,
    endIsNow: true,
  );

  /// Rolling Philippine calendar-day window including today.
  static ReportRange lastDays(
    DateTime now,
    int days, {
    required ReportPreset preset,
  }) {
    final safeDays = days < 1 ? 1 : days;
    final farm = monitoringFarmTime(now);
    final start = monitoringFarmDateTime(
      farm.year,
      farm.month,
      farm.day - (safeDays - 1),
    );
    return ReportRange(
      preset: preset,
      start: start,
      endExclusive: now,
      endIsNow: true,
    );
  }

  static ReportRange custom(
    DateTime startDay,
    DateTime endDayInclusive,
    DateTime now,
  ) {
    final start = _startOfDay(startDay);
    final endDay = _startOfDay(endDayInclusive);
    final nextDay = monitoringFarmDateTime(
      endDayInclusive.year,
      endDayInclusive.month,
      endDayInclusive.day + 1,
    );
    final reachesNow =
        nextDay.isAfter(now) && !endDay.isAfter(_farmStartOfDay(now));
    return ReportRange(
      preset: ReportPreset.custom,
      start: start,
      endExclusive: reachesNow ? now : nextDay,
      endIsNow: reachesNow,
    );
  }

  static const int maxCustomDays = 31;
  static const Duration minCustomDuration = Duration(hours: 1);

  /// Exact start/end custom window selected by the shared date-time picker.
  ///
  /// [endExclusive] is clamped to [now] so the report never includes future
  /// time, matching the preset report ranges.
  static ReportRange customSpan(
    DateTime start,
    DateTime endExclusive,
    DateTime now,
  ) {
    final effectiveEnd = endExclusive.isAfter(now) ? now : endExclusive;
    return ReportRange(
      preset: ReportPreset.custom,
      start: start,
      endExclusive: effectiveEnd,
      endIsNow: !effectiveEnd.isBefore(now),
    );
  }

  /// User-facing validation shared by Analytics and Reports custom pickers.
  static String? validateCustomSpan(
    DateTime start,
    DateTime endExclusive,
    DateTime now,
  ) {
    if (start.isAfter(now)) return 'Start time cannot be in the future.';
    if (endExclusive.isAfter(now)) return 'End time cannot be in the future.';
    if (!endExclusive.isAfter(start)) return 'End must be after the start.';
    final span = endExclusive.difference(start);
    if (span < minCustomDuration) {
      return 'Choose a range of at least 1 hour.';
    }
    if (span > const Duration(days: maxCustomDays)) {
      return 'Custom range cannot exceed $maxCustomDays days.';
    }
    return null;
  }

  /// Returns a user-facing reason when a custom day range cannot be used.
  static String? validateCustom(
    DateTime startDay,
    DateTime endDayInclusive,
    DateTime now,
  ) {
    final start = _startOfDay(startDay);
    final endDay = _startOfDay(endDayInclusive);
    final today = _farmStartOfDay(now);
    if (endDay.isBefore(start)) {
      return 'End date must be on or after the start date.';
    }
    if (endDay.isAfter(today)) {
      return 'Future dates are not available.';
    }
    final nextDay = endDay.add(const Duration(days: 1));
    final endExclusive = nextDay.isAfter(now) ? now : nextDay;
    if (!endExclusive.isAfter(start)) {
      return 'The selected range contains no time to report.';
    }
    if (endExclusive.difference(start) > const Duration(days: maxCustomDays)) {
      return 'Custom range cannot exceed $maxCustomDays days.';
    }
    return null;
  }
}

/// Weighted aggregate over valid readings or hourly summaries.
class MetricAggregate {
  const MetricAggregate({
    this.minValue,
    this.maxValue,
    this.sum = 0,
    this.count = 0,
  });

  static const empty = MetricAggregate();

  final double? minValue;
  final double? maxValue;
  final double sum;
  final int count;

  bool get hasData => count > 0;

  double? get average => count > 0 ? sum / count : null;
}

class MetricAccumulator {
  double? _min;
  double? _max;
  double _sum = 0;
  int _count = 0;

  bool get hasData => _count > 0;

  void add({
    required double minValue,
    required double maxValue,
    required double sum,
    required int count,
  }) {
    if (count <= 0 ||
        !minValue.isFinite ||
        !maxValue.isFinite ||
        !sum.isFinite ||
        maxValue < minValue) {
      return;
    }
    if (_min == null || minValue < _min!) _min = minValue;
    if (_max == null || maxValue > _max!) _max = maxValue;
    _sum += sum;
    _count += count;
  }

  MetricAggregate snapshot() =>
      MetricAggregate(minValue: _min, maxValue: _max, sum: _sum, count: _count);
}

enum TrendDirection { rising, falling, stable, unavailable }

/// Overall summary for one metric, plus a first-half / second-half comparison
/// used for the reported trend.
class MetricSummary {
  const MetricSummary({
    required this.overall,
    required this.firstHalf,
    required this.secondHalf,
  });

  static const empty = MetricSummary(
    overall: MetricAggregate.empty,
    firstHalf: MetricAggregate.empty,
    secondHalf: MetricAggregate.empty,
  );

  final MetricAggregate overall;
  final MetricAggregate firstHalf;
  final MetricAggregate secondHalf;

  bool get hasData => overall.hasData;

  /// Second-half average minus first-half average, or null when either half
  /// has no valid readings.
  double? get trendDelta {
    final first = firstHalf.average;
    final second = secondHalf.average;
    if (first == null || second == null) return null;
    return second - first;
  }

  TrendDirection trendDirection(double flatThreshold) {
    final delta = trendDelta;
    if (delta == null) return TrendDirection.unavailable;
    if (delta.abs() < flatThreshold) return TrendDirection.stable;
    return delta > 0 ? TrendDirection.rising : TrendDirection.falling;
  }
}

/// One trend rule for Analytics, Reports and exports: compare the weighted
/// average of the first half with the weighted average of the second half,
/// using the shared per-unit flat threshold.
TrendDirection monitoringTrendDirection({
  required double? firstHalfAverage,
  required double? secondHalfAverage,
  required String unit,
}) {
  if (firstHalfAverage == null || secondHalfAverage == null) {
    return TrendDirection.unavailable;
  }
  final delta = secondHalfAverage - firstHalfAverage;
  if (delta.abs() < monitoringFlatThreshold(unit)) {
    return TrendDirection.stable;
  }
  return delta > 0 ? TrendDirection.rising : TrendDirection.falling;
}

/// Plain-language trend labels used everywhere, separate from range status.
String monitoringTrendLabel(TrendDirection direction) => switch (direction) {
  TrendDirection.rising => 'Rising',
  TrendDirection.falling => 'Falling',
  TrendDirection.stable => 'Staying about the same',
  TrendDirection.unavailable => 'Not enough data',
};

/// One time bucket (hourly or daily) in the report breakdown.
class ReportBucket {
  const ReportBucket({
    required this.start,
    required this.pigTemp,
    required this.humidity,
    required this.airTemp,
  });

  final DateTime start;
  final MetricAggregate pigTemp;
  final MetricAggregate humidity;
  final MetricAggregate airTemp;

  bool get hasData => pigTemp.hasData || humidity.hasData || airTemp.hasData;
}

/// Records how the report was assembled and where data was missing.
class ReportCoverage {
  const ReportCoverage({
    this.hourlyHoursUsed = 0,
    this.rawReadingsUsed = 0,
    this.rawSegmentsLoaded = 0,
    this.missingHours = 0,
  });

  final int hourlyHoursUsed;
  final int rawReadingsUsed;
  final int rawSegmentsLoaded;
  final int missingHours;

  bool get hasSensorData => hourlyHoursUsed > 0 || rawReadingsUsed > 0;
  bool get hasGaps => missingHours > 0;
}

class SprinklerReportSummary {
  const SprinklerReportSummary({
    required this.runs,
    required this.appliedWaterRuns,
    required this.automaticRuns,
    required this.manualRuns,
    required this.unknownModeRuns,
    required this.observedOnlyRuns,
    required this.failedRuns,
    required this.unknownStatusRuns,
    required this.totalWateringDuration,
    required this.durationIncomplete,
    required this.fromCache,
  });

  /// Runs recorded in the selected range, newest first.
  final List<SprinklerRun> runs;

  /// Outcome categories. These add up to [runs].length:
  /// applied water + failed + observed + unknown status.
  final int appliedWaterRuns;
  final int observedOnlyRuns;
  final int failedRuns;
  final int unknownStatusRuns;

  /// Activation-mode categories over all recorded runs. These add up to
  /// [runs].length and are independent of the outcome categories.
  final int automaticRuns;
  final int manualRuns;
  final int unknownModeRuns;

  final Duration totalWateringDuration;
  final bool durationIncomplete;
  final bool fromCache;

  bool get hasRuns => runs.isNotEmpty;
  SprinklerRun? get latestRun => runs.isEmpty ? null : runs.first;

  /// Runs that applied water and were no longer running at report generation.
  int get completedRuns =>
      appliedWaterRuns -
      runs.where((r) => r.status == RunStatus.inProgress).length;

  int get runningRuns =>
      runs.where((r) => r.status == RunStatus.inProgress).length;

  int get interruptedRuns =>
      runs.where((r) => r.status == RunStatus.interrupted).length;
}

/// Accurate, shared descriptions of incomplete sprinkler statistics.
List<String> sprinklerReportWarnings(SprinklerReportSummary summary) {
  final warnings = <String>[];
  if (summary.runningRuns > 0) {
    final n = summary.runningRuns;
    warnings.add(
      '$n run${n == 1 ? ' was' : 's were'} still running when this report was '
      'generated; the watering time for ${n == 1 ? 'it' : 'them'} is counted '
      'only up to the report time and is not final.',
    );
  }
  if (summary.observedOnlyRuns > 0) {
    final n = summary.observedOnlyRuns;
    warnings.add(
      '$n observed-only run${n == 1 ? '' : 's'} had no confirmed watering '
      'cycle, so ${n == 1 ? 'it is' : 'they are'} not included in total '
      'watering time.',
    );
  }
  if (summary.failedRuns > 0) {
    final n = summary.failedRuns;
    warnings.add(
      '$n failed run${n == 1 ? '' : 's'} recorded; failed runs did not apply '
      'water and are not included in total watering time.',
    );
  }
  if (summary.unknownStatusRuns > 0) {
    final n = summary.unknownStatusRuns;
    warnings.add(
      '$n run${n == 1 ? '' : 's'} had an unknown status and '
      '${n == 1 ? 'is' : 'are'} not included in total watering time.',
    );
  }
  if (summary.durationIncomplete &&
      summary.runningRuns == 0 &&
      summary.observedOnlyRuns == 0 &&
      summary.unknownStatusRuns == 0) {
    warnings.add(
      'Some runs are missing a confirmed start or end time, so total watering '
      'time is a lower bound.',
    );
  }
  return warnings;
}

/// Complete sensor + sprinkler report for one range.
class MonitoringReport {
  const MonitoringReport({
    required this.range,
    required this.generatedAt,
    required this.bucketSize,
    required this.buckets,
    required this.pigTemp,
    required this.humidity,
    required this.airTemp,
    required this.coverage,
    required this.sprinklerAvailable,
    this.sprinkler,
    this.sprinklerError,
  });

  final ReportRange range;
  final DateTime generatedAt;
  final Duration bucketSize;
  final List<ReportBucket> buckets;
  final MetricSummary pigTemp;
  final MetricSummary humidity;
  final MetricSummary airTemp;
  final ReportCoverage coverage;

  /// False when the account/controller cannot read sprinkler history.
  final bool sprinklerAvailable;
  final SprinklerReportSummary? sprinkler;
  final String? sprinklerError;

  bool get hasSensorData =>
      pigTemp.hasData || humidity.hasData || airTemp.hasData;
  bool get hasAnyData => hasSensorData || (sprinkler?.hasRuns ?? false);
}

/// Aggregates sprinkler runs clipped to the selected report window.
SprinklerReportSummary buildSprinklerReportSummary(
  Iterable<SprinklerRun> runs, {
  required DateTime rangeStart,
  required DateTime rangeEndExclusive,
  required DateTime now,
  bool fromCache = false,
}) {
  DateTime? runEnd(SprinklerRun run) {
    if (run.status == RunStatus.observed) return run.observedOffAt;
    if (run.status == RunStatus.inProgress) return now;
    final start = run.startedAt;
    return run.completedAt ??
        (start != null && run.duration != null
            ? start.add(run.duration!)
            : null);
  }

  final matches = <SprinklerRun>[];
  for (final run in runs) {
    final start = run.startedAt ?? run.recordedAt;
    if (!start.isBefore(rangeEndExclusive)) continue;
    final end = runEnd(run);
    if (end == null) {
      // Point-in-time runs without an end belong to the range when their
      // recorded start falls inside it.
      if (start.isBefore(rangeStart)) continue;
    } else if (!end.isAfter(rangeStart)) {
      // A run that started before the range and ended before it began is
      // not part of this report.
      if (start.isBefore(rangeStart)) continue;
    }
    matches.add(run);
  }
  matches.sort((a, b) {
    final aStart = a.startedAt ?? a.recordedAt;
    final bStart = b.startedAt ?? b.recordedAt;
    final byTime = bStart.compareTo(aStart);
    return byTime != 0 ? byTime : b.id.compareTo(a.id);
  });

  var applied = 0;
  var automatic = 0;
  var manual = 0;
  var unknownMode = 0;
  var observed = 0;
  var failed = 0;
  var unknownStatus = 0;
  var incomplete = false;
  final intervals = <(DateTime, DateTime)>[];

  for (final run in matches) {
    // Mode categories cover every recorded run, including failed or observed.
    switch (run.mode) {
      case ActivationMode.automatic:
        automatic++;
        break;
      case ActivationMode.manual:
        manual++;
        break;
      case ActivationMode.unknown:
        unknownMode++;
        break;
    }
    if (run.status == RunStatus.observed) {
      observed++;
      incomplete = true;
      continue;
    }
    if (run.status == RunStatus.failed) {
      failed++;
      continue;
    }
    if (!run.appliedWater) {
      unknownStatus++;
      incomplete = true;
      continue;
    }
    applied++;
    final start = run.startedAt;
    if (start == null) {
      incomplete = true;
      continue;
    }
    final DateTime? end;
    if (run.status == RunStatus.inProgress) {
      end = now;
      incomplete = true;
    } else {
      end =
          run.completedAt ??
          (run.duration != null ? start.add(run.duration!) : null);
    }
    if (end == null || end.isBefore(start)) {
      incomplete = true;
      continue;
    }
    intervals.add((start, end));
  }

  final duration = mergedWateringDuration(
    intervals,
    rangeStart: rangeStart,
    rangeEndExclusive: rangeEndExclusive,
  );

  return SprinklerReportSummary(
    runs: List.unmodifiable(matches),
    appliedWaterRuns: applied,
    automaticRuns: automatic,
    manualRuns: manual,
    unknownModeRuns: unknownMode,
    observedOnlyRuns: observed,
    failedRuns: failed,
    unknownStatusRuns: unknownStatus,
    totalWateringDuration: duration,
    durationIncomplete: incomplete,
    fromCache: fromCache,
  );
}

/// One shared wording for missing hourly summaries on screen and in exports.
String monitoringMissingHoursMessage(int count) {
  final hours = count == 1 ? '1 completed hour had' : '$count completed hours had';
  final verb = count == 1 ? 'was' : 'were';
  return '$hours no hourly summary and $verb left out of averages, trends and '
      'charts instead of being filled with zeros.';
}

/// Limitations and data-source notes shown on screen and in exports.
List<String> reportDataNotes(
  MonitoringReport report, {
  bool temperatureOnly = false,
  bool includeNoDataNote = true,
  bool includeSprinklerWarnings = true,
  bool includeMissingHoursNote = true,
}) {
  final notes = <String>[];
  final coverage = report.coverage;
  final hasSelectedData = temperatureOnly
      ? report.pigTemp.hasData
      : report.hasSensorData;
  if (includeNoDataNote && !hasSelectedData) {
    notes.add(
      temperatureOnly
          ? 'No valid pig surface temperature readings were found in the '
                'selected range.'
          : 'No valid sensor readings were found in the selected range.',
    );
  }
  if (hasSelectedData) {
    if (coverage.hourlyHoursUsed > 0 && coverage.rawReadingsUsed > 0) {
      notes.add(
        'Average values use hourly summarized sensor data for completed hours '
        'and recent sensor readings for today or partial hours.',
      );
    } else if (coverage.hourlyHoursUsed > 0) {
      notes.add('Average values use hourly summarized sensor data.');
    } else if (coverage.rawReadingsUsed > 0) {
      notes.add('Average values use recent sensor readings.');
    }
    if (coverage.missingHours > 0 && includeMissingHoursNote) {
      notes.add(
        'Some monitoring periods have incomplete data: '
        '${monitoringMissingHoursMessage(coverage.missingHours)}',
      );
    }
    notes.add(
      'Average values are calculated based on the number of valid sensor '
      'readings recorded during each period. Trends compare the weighted '
      'average of the first half of the range with the second half; missing '
      'periods are not filled in.',
    );
  }
  if (!report.sprinklerAvailable) {
    notes.add(
      'Sprinkler activity is unavailable because this account cannot read sprinkler history.',
    );
  } else if (report.sprinklerError != null) {
    notes.add(
      'Sprinkler activity could not be loaded: ${report.sprinklerError}',
    );
  } else if (report.sprinkler?.fromCache == true) {
    notes.add(
      'Sprinkler activity came from the offline cache; reconnect and refresh for server-confirmed history.',
    );
  }
  final sprinkler = report.sprinkler;
  if (includeSprinklerWarnings && sprinkler != null) {
    notes.addAll(sprinklerReportWarnings(sprinkler));
  }
  notes.add('All times are shown in Philippine Time (UTC+8).');
  return notes;
}
