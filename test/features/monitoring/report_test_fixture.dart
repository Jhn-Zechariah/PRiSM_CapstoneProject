import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_time.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';

/// Synthetic report objects used only by tests and PDF sample generation.
MonitoringReport buildFixtureReport({
  bool includeData = true,
  bool includeSprinkler = true,
  DateTime? generatedAt,
}) {
  final start = monitoringFarmDateTime(2026, 12, 21, 8);
  final end = monitoringFarmDateTime(2026, 12, 21, 12);
  final range = ReportRange(
    preset: ReportPreset.custom,
    start: start,
    endExclusive: end,
  );
  final generated =
      generatedAt ?? monitoringFarmDateTime(2026, 12, 21, 12, 5);

  if (!includeData) {
    return MonitoringReport(
      range: range,
      generatedAt: generated,
      bucketSize: const Duration(hours: 1),
      buckets: const [],
      pigTemp: MetricSummary.empty,
      humidity: MetricSummary.empty,
      airTemp: MetricSummary.empty,
      coverage: const ReportCoverage(missingHours: 4),
      sprinklerAvailable: false,
    );
  }

  MetricAggregate aggregate(double average, {double spread = 0.5}) =>
      MetricAggregate(
        minValue: average - spread,
        maxValue: average + spread,
        sum: average * 4,
        count: 4,
      );

  final pigAverages = [34.5, 34.8, 35.2, 35.9];
  final humidityAverages = [56.0, 57.0, 58.5, 59.5];
  final airAverages = [25.0, 26.0, 27.0, 26.8];

  final buckets = <ReportBucket>[
    for (var i = 0; i < 4; i++)
      ReportBucket(
        start: start.add(Duration(hours: i)),
        pigTemp: aggregate(pigAverages[i]),
        humidity: aggregate(humidityAverages[i], spread: 1.0),
        airTemp: aggregate(airAverages[i], spread: 1.0),
      ),
  ];

  MetricSummary summarize(List<double> averages) {
    MetricAggregate combine(Iterable<double> values) {
      final list = values.toList();
      return MetricAggregate(
        minValue: list.reduce((a, b) => a < b ? a : b) - 0.5,
        maxValue: list.reduce((a, b) => a > b ? a : b) + 0.5,
        sum: list.fold(0, (total, value) => total + value * 4),
        count: list.length * 4,
      );
    }

    return MetricSummary(
      overall: combine(averages),
      firstHalf: combine(averages.take(2)),
      secondHalf: combine(averages.skip(2)),
    );
  }

  final sprinklerSummary = includeSprinkler
      ? buildSprinklerReportSummary(
          [
            SprinklerRun(
              id: 'test-run-1',
              recordedAt: monitoringFarmDateTime(2026, 12, 21, 9, 10),
              startedAt: monitoringFarmDateTime(2026, 12, 21, 9, 10),
              completedAt: monitoringFarmDateTime(2026, 12, 21, 9, 15),
              duration: const Duration(minutes: 5),
              mode: ActivationMode.automatic,
              status: RunStatus.completed,
              stopReason: 'Timer complete',
            ),
          ],
          rangeStart: start,
          rangeEndExclusive: end,
          now: generated,
        )
      : null;

  return MonitoringReport(
    range: range,
    generatedAt: generated,
    bucketSize: const Duration(hours: 1),
    buckets: buckets,
    pigTemp: summarize(pigAverages),
    humidity: summarize(humidityAverages),
    airTemp: summarize(airAverages),
    coverage: const ReportCoverage(
      hourlyHoursUsed: 4,
      rawReadingsUsed: 0,
      missingHours: 0,
    ),
    sprinklerAvailable: includeSprinkler,
    sprinkler: sprinklerSummary,
  );
}
