import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:prism_app/features/monitoring/data/monitoring_report_export.dart';
import 'package:prism_app/features/monitoring/data/monitoring_report_service.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_time.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';

DateTime _farm(int year, int month, int day, [int hour = 0, int minute = 0]) =>
    monitoringFarmDateTime(year, month, day, hour, minute);

Map<String, dynamic> _hourlySummary({
  double pigMin = 35,
  double pigMax = 37,
  double pigSum = 144,
  int pigCount = 4,
  double humMin = 60,
  double humMax = 70,
  double humSum = 260,
  int humCount = 4,
  double airMin = 25,
  double airMax = 30,
  double airSum = 110,
  int airCount = 4,
}) => {
  'min': pigMin,
  'max': pigMax,
  'sum': pigSum,
  'count': pigCount,
  'humMin': humMin,
  'humMax': humMax,
  'humSum': humSum,
  'humCount': humCount,
  'tempMin': airMin,
  'tempMax': airMax,
  'tempSum': airSum,
  'tempCount': airCount,
};

RawReportReading _raw(
  DateTime timestamp, {
  double? pig = 36.5,
  bool pigValid = true,
  double? humidity = 65,
  bool humidityValid = true,
  double? air = 27,
  bool airValid = true,
}) => RawReportReading(timestamp, {
  'timestamp': timestamp,
  'pigBodyTemp': pig,
  'pigBodyTempValid': pigValid,
  'ambientHumidity': humidity,
  'ambientHumidityValid': humidityValid,
  'ambientTemp': air,
  'ambientTempValid': airValid,
});

void main() {
  final clockNow = _farm(2026, 12, 21, 15, 30);

  test('combines past hourly summaries with today raw readings and flags gaps',
      () async {
    final start = _farm(2026, 12, 20, 22);
    final end = _farm(2026, 12, 21, 15, 30);
    final range = ReportRange(
      preset: ReportPreset.custom,
      start: start,
      endExclusive: end,
      endIsNow: true,
    );
    final hourlyCalls = <(DateTime, DateTime)>[];
    final rawCalls = <(DateTime, DateTime)>[];

    final service = MonitoringReportService(
      clock: () => clockNow,
      hourlyLoader: (from, until) async {
        hourlyCalls.add((from, until));
        return {
          _farm(2026, 12, 20, 22).millisecondsSinceEpoch: _hourlySummary(),
          // 23:00 is intentionally missing.
        };
      },
      rawLoader: (from, until) async {
        rawCalls.add((from, until));
        return [
          _raw(_farm(2026, 12, 21, 0, 5), pig: 36.5, humidity: 65, air: 27),
          _raw(_farm(2026, 12, 21, 12, 5), pig: 38, humidity: 70, air: 29),
        ];
      },
      sprinklerLoader: (from, until) async => SprinklerRunsForReport(
        runs: [
          SprinklerRun(
            id: 'run-1',
            recordedAt: _farm(2026, 12, 21, 1),
            startedAt: _farm(2026, 12, 21, 1),
            completedAt: _farm(2026, 12, 21, 1, 2),
            duration: const Duration(minutes: 2),
            mode: ActivationMode.automatic,
            status: RunStatus.completed,
            stopReason: 'Timer complete',
          ),
        ],
      ),
    );

    final report = await service.build(range);

    expect(hourlyCalls, [(_farm(2026, 12, 20, 22), _farm(2026, 12, 21))]);
    expect(rawCalls, [(_farm(2026, 12, 21), end)]);
    expect(report.coverage.hourlyHoursUsed, 1);
    expect(report.coverage.rawReadingsUsed, 2);
    expect(report.coverage.rawSegmentsLoaded, 1);
    expect(report.coverage.missingHours, 1);
    expect(report.buckets, hasLength(3));

    final pig = report.pigTemp;
    expect(pig.overall.count, 6);
    expect(pig.overall.minValue, 35);
    expect(pig.overall.maxValue, 38);
    expect(pig.overall.average, closeTo((144 + 36.5 + 38) / 6, 0.0001));
    expect(pig.firstHalf.count, 5);
    expect(pig.secondHalf.count, 1);
    expect(pig.trendDelta, closeTo(38 - (144 + 36.5) / 5, 0.0001));
    expect(pig.trendDirection(0.3), TrendDirection.rising);

    expect(report.humidity.overall.count, 6);
    expect(report.airTemp.overall.count, 6);
    expect(report.airTemp.overall.minValue, 25);
    expect(report.airTemp.overall.maxValue, 30);
    expect(report.sprinklerAvailable, isTrue);
    expect(report.sprinkler?.automaticRuns, 1);
    expect(report.sprinkler?.totalWateringDuration, const Duration(minutes: 2));

    final csv = buildMonitoringReportCsv(report);
    expect(csv, contains('PRiSM Farm Monitoring Report'));
    expect(csv, contains('Pig surface temperature'));
    expect(csv, contains('Scheduled'));
    expect(csv, contains('Timer complete'));
    expect(csv, contains('1 completed hour had no hourly summary'));

    final pdf = await buildMonitoringReportPdf(report);
    expect(pdf.length, greaterThan(1000));
    expect(String.fromCharCodes(pdf.take(4)), '%PDF');
  });

  test('short past ranges fall back to raw readings when hourly summaries are missing',
      () async {
    final range = ReportRange(
      preset: ReportPreset.custom,
      start: _farm(2026, 12, 20, 10),
      endExclusive: _farm(2026, 12, 20, 13),
    );
    final rawCalls = <(DateTime, DateTime)>[];

    final service = MonitoringReportService(
      clock: () => clockNow,
      hourlyLoader: (from, until) async => const {},
      rawLoader: (from, until) async {
        rawCalls.add((from, until));
        return [_raw(from.add(const Duration(minutes: 15)), pig: 36)];
      },
    );

    final report = await service.build(range);

    expect(rawCalls, [
      (_farm(2026, 12, 20, 10), _farm(2026, 12, 20, 11)),
      (_farm(2026, 12, 20, 11), _farm(2026, 12, 20, 12)),
      (_farm(2026, 12, 20, 12), _farm(2026, 12, 20, 13)),
    ]);
    expect(report.coverage.hourlyHoursUsed, 0);
    expect(report.coverage.rawReadingsUsed, 3);
    expect(report.coverage.missingHours, 0);
    expect(report.pigTemp.overall.count, 3);
    expect(report.sprinklerAvailable, isFalse);
    expect(report.sprinkler, isNull);
    expect(report.sprinklerError, isNull);
  });

  test('Today uses only raw readings and reports unavailable sprinkler history',
      () async {
    var hourlyCalled = false;
    final rawCalls = <(DateTime, DateTime)>[];
    final range = ReportRange.today(clockNow);

    final service = MonitoringReportService(
      clock: () => clockNow,
      hourlyLoader: (from, until) async {
        hourlyCalled = true;
        return const {};
      },
      rawLoader: (from, until) async {
        rawCalls.add((from, until));
        return [_raw(_farm(2026, 12, 21, 8), pig: 36.2)];
      },
    );

    final report = await service.build(range);

    expect(hourlyCalled, isFalse);
    expect(rawCalls, [(_farm(2026, 12, 21), clockNow)]);
    expect(report.coverage.hourlyHoursUsed, 0);
    expect(report.coverage.rawReadingsUsed, 1);
    expect(report.sprinklerAvailable, isFalse);
    expect(report.pigTemp.overall.average, 36.2);
  });

  test('invalid raw and hourly sensor values are ignored', () async {
    final range = ReportRange.today(clockNow);
    final service = MonitoringReportService(
      clock: () => clockNow,
      rawLoader: (from, until) async => [
        _raw(
          _farm(2026, 12, 21, 9),
          pig: 40,
          pigValid: false,
          humidity: 0,
          humidityValid: true,
          air: 80,
          airValid: true,
        ),
        _raw(
          _farm(2026, 12, 21, 10),
          humidity: 101,
          humidityValid: true,
          air: -40,
          airValid: true,
          pig: 81,
          pigValid: true,
        ),
      ],
    );

    final report = await service.build(range);

    expect(report.hasSensorData, isFalse);
    expect(report.coverage.rawReadingsUsed, 0);
    expect(reportDataNotes(report).first, contains('No valid sensor readings'));
    expect(buildMonitoringReportCsv(report), contains('No valid sensor readings'));
  });

  test('sprinkler errors do not prevent the sensor report from loading', () async {
    final range = ReportRange.today(clockNow);
    final service = MonitoringReportService(
      clock: () => clockNow,
      rawLoader: (from, until) async => [
        _raw(_farm(2026, 12, 21, 9), pig: 36.2),
      ],
      sprinklerLoader: (from, until) =>
          Future.error(TimeoutException('slow')),
    );

    final report = await service.build(range);

    expect(report.hasSensorData, isTrue);
    expect(report.sprinklerAvailable, isTrue);
    expect(report.sprinkler, isNull);
    expect(report.sprinklerError, contains('did not respond in time'));
    expect(reportDataNotes(report).join(' '), contains('could not be loaded'));
  });

  test('CSV export separates preferred range, average status and trend', () {
    final range = ReportRange(
      preset: ReportPreset.custom,
      start: _farm(2026, 12, 20, 22),
      endExclusive: _farm(2026, 12, 21, 2),
      endIsNow: false,
    );
    const summary = MetricSummary(
      overall: MetricAggregate(
        minValue: 35,
        maxValue: 38,
        sum: 219.5,
        count: 6,
      ),
      firstHalf: MetricAggregate(minValue: 35, maxValue: 36.5, sum: 107.5, count: 3),
      secondHalf: MetricAggregate(minValue: 36.5, maxValue: 38, sum: 112, count: 3),
    );
    final bucket = ReportBucket(
      start: _farm(2026, 12, 20, 22),
      pigTemp: const MetricAggregate(
        minValue: 35,
        maxValue: 37,
        sum: 108,
        count: 3,
      ),
      humidity: const MetricAggregate(
        minValue: 50,
        maxValue: 55,
        sum: 157,
        count: 3,
      ),
      airTemp: const MetricAggregate(
        minValue: 20,
        maxValue: 34,
        sum: 81,
        count: 3,
      ),
    );
    final report = MonitoringReport(
      range: range,
      generatedAt: _farm(2026, 12, 21, 2),
      bucketSize: const Duration(hours: 1),
      buckets: [bucket],
      pigTemp: summary,
      humidity: const MetricSummary(
        overall: MetricAggregate(
          minValue: 50,
          maxValue: 55,
          sum: 157,
          count: 3,
        ),
        firstHalf: MetricAggregate(sum: 53, count: 1),
        secondHalf: MetricAggregate(sum: 104, count: 2),
      ),
      airTemp: const MetricSummary(
        overall: MetricAggregate(
          minValue: 20,
          maxValue: 34,
          sum: 81,
          count: 3,
        ),
        firstHalf: MetricAggregate(sum: 40, count: 1),
        secondHalf: MetricAggregate(sum: 41, count: 2),
      ),
      coverage: const ReportCoverage(),
      sprinklerAvailable: false,
    );

    final csv = buildMonitoringReportCsv(report);
    expect(csv, contains('"Preferred range","Average status"'));
    expect(csv, contains('"Pig surface temperature","32\u201337 \u00B0C"'));
    expect(csv, contains('"Air humidity","60\u201370%"'));
    expect(csv, contains('"Air temperature","15\u201330 \u00B0C"'));
    expect(csv, contains('"Average within preferred range"'));
    expect(csv, contains('"Average below preferred range"'));
    expect(csv, contains('"Trend direction (separate from status)"'));
    // 36.58 average is in range, even though the trend is rising.
    expect(csv, contains('Rising ('));
    expect(csv, contains('Pig surface temperature lowest recorded'));
    expect(csv, contains('Air humidity lowest recorded'));
    expect(csv, contains('Air temperature lowest recorded'));

    final temperatureCsv = buildMonitoringReportCsv(
      report,
      temperatureOnly: true,
    );
    expect(temperatureCsv, contains('PRiSM Pig Surface Temperature Report'));
    expect(temperatureCsv, isNot(contains('Air humidity')));
    expect(temperatureCsv, isNot(contains('Air temperature')));
    expect(
      temperatureCsv,
      contains('Pig surface temperature lowest recorded'),
    );

    expect(
      reportMetricStatusLabel(36.6, low: 32, high: 37),
      'Average within preferred range',
    );
    expect(
      reportMetricStatusLabel(null, low: 32, high: 37),
      'No valid readings',
    );
    expect(
      reportPreferredRangeText(low: 60, high: 70, unit: '%'),
      '60\u201370%',
    );
    expect(
      reportMetricTrendText(
        summary,
        unit: '\u00B0C',
        flatThreshold: 0.3,
      ),
      startsWith('Rising (+'),
    );
  });
}
