import 'package:flutter_test/flutter_test.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_thresholds.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_time.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';

void main() {
  group('ReportRange', () {
    final now = monitoringFarmDateTime(2026, 12, 21, 15, 30);

    test('preset ranges end now and include the expected calendar days', () {
      final today = ReportRange.today(now);
      expect(today.start, monitoringFarmDateTime(2026, 12, 21));
      expect(today.endExclusive, now);
      expect(today.endIsNow, isTrue);

      final week = ReportRange.lastDays(
        now,
        7,
        preset: ReportPreset.last7Days,
      );
      expect(week.start, monitoringFarmDateTime(2026, 12, 15));
      expect(week.endExclusive, now);

      final month = ReportRange.lastDays(
        now,
        30,
        preset: ReportPreset.last30Days,
      );
      expect(month.start, monitoringFarmDateTime(2026, 11, 22));
      expect(month.endExclusive, now);
    });

    test('custom range clamps today to now and validates 31 days', () {
      final custom = ReportRange.custom(
        DateTime(2026, 12, 15),
        DateTime(2026, 12, 21),
        now,
      );
      expect(custom.start, monitoringFarmDateTime(2026, 12, 15));
      expect(custom.endExclusive, now);
      expect(custom.endIsNow, isTrue);

      final past = ReportRange.custom(
        DateTime(2026, 12, 1),
        DateTime(2026, 12, 15),
        now,
      );
      expect(past.endExclusive, monitoringFarmDateTime(2026, 12, 16));
      expect(past.endIsNow, isFalse);

      expect(
        ReportRange.validateCustom(
          DateTime(2026, 12, 1),
          DateTime(2026, 12, 31),
          now,
        ),
        isNotNull,
      );
      expect(
        ReportRange.validateCustom(
          DateTime(2026, 12, 1),
          DateTime(2026, 12, 31),
          monitoringFarmDateTime(2027, 1, 1),
        ),
        isNull,
      );
      expect(
        ReportRange.validateCustom(
          DateTime(2026, 12, 21),
          DateTime(2026, 12, 22),
          now,
        ),
        isNotNull,
      );
      expect(
        ReportRange.validateCustom(
          DateTime(2026, 12, 22),
          DateTime(2026, 12, 21),
          now,
        ),
        isNotNull,
      );
    });

    test('customSpan keeps exact date/time and clamps future ends to now', () {
      final start = monitoringFarmDateTime(2026, 12, 20, 8, 15);
      final pastEnd = monitoringFarmDateTime(2026, 12, 21, 9, 45);
      final exact = ReportRange.customSpan(start, pastEnd, now);
      expect(exact.preset, ReportPreset.custom);
      expect(exact.start, start);
      expect(exact.endExclusive, pastEnd);
      expect(exact.endIsNow, isFalse);

      final futureEnd = monitoringFarmDateTime(2026, 12, 21, 18);
      final clamped = ReportRange.customSpan(start, futureEnd, now);
      expect(clamped.endExclusive, now);
      expect(clamped.endIsNow, isTrue);
    });

    test('validateCustomSpan shares Analytics/Reports limits and messages', () {
      final now = monitoringFarmDateTime(2026, 12, 21, 15, 30);
      expect(
        ReportRange.validateCustomSpan(
          monitoringFarmDateTime(2026, 12, 21, 8),
          monitoringFarmDateTime(2026, 12, 21, 15),
          now,
        ),
        isNull,
      );
      expect(
        ReportRange.validateCustomSpan(
          monitoringFarmDateTime(2026, 12, 21, 16),
          monitoringFarmDateTime(2026, 12, 21, 17),
          now,
        ),
        'Start time cannot be in the future.',
      );
      expect(
        ReportRange.validateCustomSpan(
          monitoringFarmDateTime(2026, 12, 21, 8),
          monitoringFarmDateTime(2026, 12, 21, 16),
          now,
        ),
        'End time cannot be in the future.',
      );
      expect(
        ReportRange.validateCustomSpan(
          monitoringFarmDateTime(2026, 12, 21, 10),
          monitoringFarmDateTime(2026, 12, 21, 9),
          now,
        ),
        isNotNull,
      );
      expect(
        ReportRange.validateCustomSpan(
          monitoringFarmDateTime(2026, 12, 21, 10),
          monitoringFarmDateTime(2026, 12, 21, 10, 30),
          now,
        ),
        'Choose a range of at least 1 hour.',
      );
      expect(
        ReportRange.validateCustomSpan(
          monitoringFarmDateTime(2026, 11, 1),
          monitoringFarmDateTime(2026, 12, 21),
          now,
        ),
        'Custom range cannot exceed 31 days.',
      );
    });
  });

  group('Monitoring thresholds', () {
    test('classifies readings and averages at range boundaries', () {
      expect(monitoringRangeStatus(31.9, 32, 37), MonitoringRangeStatus.below);
      expect(monitoringRangeStatus(32, 32, 37), MonitoringRangeStatus.inRange);
      expect(monitoringRangeStatus(37, 32, 37), MonitoringRangeStatus.inRange);
      expect(monitoringRangeStatus(37.1, 32, 37), MonitoringRangeStatus.above);

      expect(monitoringAverageStatus(null, low: 60, high: 70), isNull);
      expect(
        monitoringAverageStatus(double.nan, low: 60, high: 70),
        isNull,
      );
      expect(
        monitoringAverageStatus(59.5, low: 60, high: 70),
        MonitoringRangeStatus.below,
      );
      expect(
        monitoringAverageStatus(65, low: 60, high: 70),
        MonitoringRangeStatus.inRange,
      );
      expect(
        monitoringAverageStatus(70.5, low: 60, high: 70),
        MonitoringRangeStatus.above,
      );
    });

    test('formats preferred ranges and status labels consistently', () {
      expect(formatMonitoringThreshold(32), '32');
      expect(formatMonitoringThreshold(37.5), '37.5');
      expect(formatMonitoringThreshold(double.infinity), '--');
      expect(
        monitoringPreferredRangeText(32, 37, '\u00B0C'),
        '32\u201337 \u00B0C',
      );
      expect(
        monitoringPreferredRangeText(60, 70, '%'),
        '60\u201370%',
      );
      expect(
        monitoringAverageStatusLabel(MonitoringRangeStatus.inRange),
        'Average within preferred range',
      );
      expect(
        monitoringAverageStatusLabel(MonitoringRangeStatus.below),
        'Average below preferred range',
      );
      expect(
        monitoringAverageStatusLabel(MonitoringRangeStatus.above),
        'Average above preferred range',
      );
      expect(
        monitoringRangeLabel(MonitoringRangeStatus.inRange),
        'Average within preferred range',
      );
    });

    test('summarizes plotted period averages, not raw readings', () {
      expect(
        monitoringPlottedInRangePercent(
          const <double>[],
          low: 32,
          high: 37,
        ),
        isNull,
      );
      expect(
        monitoringPlottedInRangePercent(
          const [35, 32, 37, 38.5, 31.5, double.nan],
          low: 32,
          high: 37,
        ),
        60,
      );
      final explanation = monitoringPlottedInRangeExplanation(
        inside: 3,
        total: 4,
        periodLabel: '3-hour',
      );
      expect(
        explanation,
        '75% of plotted 3-hour periods (3 of 4 period averages) were inside '
        'the preferred range.',
      );
      expect(
        monitoringPlottedInRangeExplanation(
          inside: 3,
          total: 4,
          periodLabel: 'hourly',
        ),
        '75% of plotted hourly periods (3 of 4 period averages) were inside '
        'the preferred range.',
      );
    });
  });

  test('MetricSummary computes weighted trend direction', () {
    const summary = MetricSummary(
      overall: MetricAggregate(
        minValue: 35,
        maxValue: 39,
        sum: 370,
        count: 10,
      ),
      firstHalf: MetricAggregate(
        minValue: 35,
        maxValue: 37,
        sum: 180,
        count: 5,
      ),
      secondHalf: MetricAggregate(
        minValue: 37,
        maxValue: 39,
        sum: 202,
        count: 5,
      ),
    );
    expect(summary.overall.average, 37);
    expect(summary.trendDelta, closeTo(4.4, 0.0001));
    expect(summary.trendDirection(0.3), TrendDirection.rising);

    const stable = MetricSummary(
      overall: MetricAggregate(),
      firstHalf: MetricAggregate(sum: 100, count: 2),
      secondHalf: MetricAggregate(sum: 100.4, count: 2),
    );
    expect(stable.trendDirection(0.3), TrendDirection.stable);
    expect(MetricSummary.empty.trendDirection(0.3), TrendDirection.unavailable);
  });

  test('sprinkler summary clips durations and counts incomplete runs', () {
    final start = DateTime.utc(2026, 12, 21, 10);
    final end = DateTime.utc(2026, 12, 21, 11);
    final now = DateTime.utc(2026, 12, 21, 11, 30);

    SprinklerRun run({
      required String id,
      required DateTime startedAt,
      DateTime? completedAt,
      Duration? duration,
      required ActivationMode mode,
      required RunStatus status,
    }) => SprinklerRun(
      id: id,
      recordedAt: startedAt,
      startedAt: startedAt,
      completedAt: completedAt,
      duration: duration,
      mode: mode,
      status: status,
    );

    final runs = [
      run(
        id: 'before-and-inside',
        startedAt: DateTime.utc(2026, 12, 21, 9, 50),
        completedAt: DateTime.utc(2026, 12, 21, 10, 15),
        duration: const Duration(minutes: 25),
        mode: ActivationMode.automatic,
        status: RunStatus.completed,
      ),
      run(
        id: 'manual',
        startedAt: DateTime.utc(2026, 12, 21, 10, 30),
        completedAt: DateTime.utc(2026, 12, 21, 10, 40),
        duration: const Duration(minutes: 10),
        mode: ActivationMode.manual,
        status: RunStatus.completed,
      ),
      run(
        id: 'in-progress',
        startedAt: DateTime.utc(2026, 12, 21, 10, 50),
        mode: ActivationMode.automatic,
        status: RunStatus.inProgress,
      ),
      run(
        id: 'observed',
        startedAt: DateTime.utc(2026, 12, 21, 10, 20),
        mode: ActivationMode.unknown,
        status: RunStatus.observed,
      ),
      run(
        id: 'failed',
        startedAt: DateTime.utc(2026, 12, 21, 10, 25),
        mode: ActivationMode.manual,
        status: RunStatus.failed,
      ),
    ];

    final summary = buildSprinklerReportSummary(
      runs,
      rangeStart: start,
      rangeEndExclusive: end,
      now: now,
      fromCache: true,
    );

    expect(summary.runs, hasLength(5));
    expect(summary.latestRun?.id, 'in-progress');
    expect(summary.appliedWaterRuns, 3);
    expect(summary.automaticRuns, 2);
    expect(summary.manualRuns, 2);
    expect(summary.unknownModeRuns, 1);
    expect(summary.observedOnlyRuns, 1);
    expect(summary.failedRuns, 1);
    expect(summary.durationIncomplete, isTrue);
    expect(summary.fromCache, isTrue);
    // 15 min clipped + 10 min + 10 min in progress clipped at range end.
    expect(summary.totalWateringDuration, const Duration(minutes: 35));
  });

  test('report notes disclose gaps, cache data and missing accounts', () {
    final range = ReportRange.today(DateTime(2026, 12, 21, 15, 30));
    final report = MonitoringReport(
      range: range,
      generatedAt: range.endExclusive,
      bucketSize: const Duration(hours: 1),
      buckets: const [],
      pigTemp: const MetricSummary(
        overall: MetricAggregate(minValue: 36, maxValue: 37, sum: 73, count: 2),
        firstHalf: MetricAggregate(sum: 36, count: 1),
        secondHalf: MetricAggregate(sum: 37, count: 1),
      ),
      humidity: MetricSummary.empty,
      airTemp: MetricSummary.empty,
      coverage: const ReportCoverage(
        hourlyHoursUsed: 2,
        rawReadingsUsed: 4,
        missingHours: 1,
      ),
      sprinklerAvailable: false,
    );

    final text = reportDataNotes(report).join(' ');
    expect(text, contains('1 completed hour had no hourly summary'));
    expect(text, contains('Sprinkler activity is unavailable'));
    expect(text, contains('Philippine Time'));
  });
}
