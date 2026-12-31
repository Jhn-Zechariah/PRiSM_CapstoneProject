import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_thresholds.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_time.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_labels.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';

const _degree = '\u00B0';
const _degreeC = '\u00B0C';

String formatReportDateTime(DateTime time) => formatMonitoringDateTime(time);

String formatReportDate(DateTime time) => formatMonitoringDate(time);

String formatReportClock(DateTime time) => formatMonitoringClock(time);

String formatReportDuration(Duration duration) =>
    formatMonitoringDuration(duration);

String formatReportNumber(double? value, {int decimals = 1}) {
  if (value == null || !value.isFinite) return '--';
  return value.toStringAsFixed(decimals);
}

String formatPigTemp(double? value) =>
    value == null ? '--' : '${value.toStringAsFixed(1)}$_degreeC';

String formatHumidity(double? value) =>
    value == null ? '--' : '${value.toStringAsFixed(1)}%';

String formatAirTemp(double? value) =>
    value == null ? '--' : '${value.toStringAsFixed(1)}$_degreeC';

String _trendText(
  MetricSummary summary, {
  required String unit,
  required double flatThreshold,
}) {
  final delta = summary.trendDelta;
  if (delta == null) return 'Not enough data';
  final direction = monitoringTrendDirection(
    firstHalfAverage: summary.firstHalf.average,
    secondHalfAverage: summary.secondHalf.average,
    unit: unit,
  );
  final sign = delta > 0 ? '+' : '';
  final amount = '$sign${delta.toStringAsFixed(1)}$unit';
  final label = monitoringTrendLabel(direction);
  return direction == TrendDirection.unavailable
      ? label
      : '$label ($amount)';
}

String reportMetricTrendText(
  MetricSummary summary, {
  required String unit,
  required double flatThreshold,
}) => _trendText(summary, unit: unit, flatThreshold: flatThreshold);

/// Preferred range shown in report summaries and exports.
String reportPreferredRangeText({
  required double low,
  required double high,
  required String unit,
}) => monitoringPreferredRangeText(low, high, unit);

/// Range status (based on the overall average, not the trend direction).
String reportMetricStatusLabel(
  double? average, {
  required double low,
  required double high,
}) {
  final status = monitoringAverageStatus(average, low: low, high: high);
  if (status == null) return 'No valid readings';
  return monitoringAverageStatusLabel(status);
}

String _modeLabel(ActivationMode mode) => sprinklerModeLabel(mode);

String _statusLabel(RunStatus status) => sprinklerStatusLabel(status);

String _fixed(double? value) =>
    value == null || !value.isFinite ? '' : value.toStringAsFixed(1);

/// The built-in PDF fonts support ASCII only, so map the report's degree
/// symbols, ranges and arrows before drawing text.
String _pdfSafe(String input) {
  final text = input
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(_degreeC, ' deg C')
      .replaceAll(_degree, ' deg')
      .replaceAll('\u2013', '-')
      .replaceAll('\u2014', '-')
      .replaceAll('\u00B7', '-')
      .replaceAll('\u2026', '...')
      .replaceAll('\u2192', '->');
  final out = StringBuffer();
  for (final rune in text.runes) {
    if (rune == 10) {
      out.writeCharCode(10);
    } else if (rune == 9 || rune == 13) {
      out.writeCharCode(32);
    } else if (rune >= 32 && rune <= 126) {
      out.writeCharCode(rune);
    } else {
      out.writeCharCode(63);
    }
  }
  return out.toString();
}

String _runEnd(SprinklerRun run) {
  if (run.status == RunStatus.inProgress) return '';
  final start = run.startedAt;
  final end = run.status == RunStatus.observed
      ? run.observedOffAt
      : run.completedAt ??
            (start != null && run.duration != null
                ? start.add(run.duration!)
                : null);
  return end == null ? '' : formatReportDateTime(end);
}

String _runDurationSeconds(SprinklerRun run, {required DateTime now}) {
  final duration = sprinklerAppliedRunDuration(run, now: now);
  return duration == null ? '' : duration.inSeconds.toString();
}

String _runDurationText(SprinklerRun run, {required DateTime now}) {
  final seconds = int.tryParse(_runDurationSeconds(run, now: now));
  if (seconds == null) return '--';
  final text = formatReportDuration(Duration(seconds: seconds));
  return run.status == RunStatus.inProgress
      ? '$text (up to report time)'
      : text;
}

class _MetricRow {
  const _MetricRow(
    this.label,
    this.summary,
    this.unit,
    this.flatThreshold,
    this.preferredLow,
    this.preferredHigh,
  );

  final String label;
  final MetricSummary summary;
  final String unit;
  final double flatThreshold;
  final double preferredLow;
  final double preferredHigh;

  String get preferredRange =>
      reportPreferredRangeText(low: preferredLow, high: preferredHigh, unit: unit);

  String get statusLabel => reportMetricStatusLabel(
    summary.overall.average,
    low: preferredLow,
    high: preferredHigh,
  );
}

List<_MetricRow> _metricRows(
  MonitoringReport report, {
  bool temperatureOnly = false,
}) => [
  _MetricRow(
    'Pig surface temperature',
    report.pigTemp,
    _degreeC,
    monitoringFlatThreshold(_degreeC),
    MonitoringThresholds.pigTempLow,
    MonitoringThresholds.pigTempHigh,
  ),
  if (!temperatureOnly) ...[
    _MetricRow(
      'Air humidity',
      report.humidity,
      '%',
      monitoringFlatThreshold('%'),
      MonitoringThresholds.humidityLow,
      MonitoringThresholds.humidityHigh,
    ),
    _MetricRow(
      'Air temperature',
      report.airTemp,
      _degreeC,
      monitoringFlatThreshold(_degreeC),
      MonitoringThresholds.airTempLow,
      MonitoringThresholds.airTempHigh,
    ),
  ],
];

String _rangeDescription(MonitoringReport report) {
  final start = formatReportDateTime(report.range.start);
  final end = formatReportDateTime(report.range.displayEnd);
  return start == end ? start : '$start \u2013 $end';
}

String buildMonitoringReportCsv(
  MonitoringReport report, {
  bool temperatureOnly = false,
}) {
  String cell(Object? value) =>
      '"${(value ?? '').toString().replaceAll('"', '""')}"';
  String row(List<Object?> cells) => cells.map(cell).join(',');
  String metricCell(double? value, String unit) =>
      value == null || !value.isFinite
      ? ''
      : '${value.toStringAsFixed(1)}$unit';

  final lines = <String>[];
  lines.add(
    row([
      temperatureOnly
          ? 'PRiSM Pig Surface Temperature Report'
          : 'PRiSM Farm Monitoring Report',
    ]),
  );
  lines.add(row(['Generated', formatReportDateTime(report.generatedAt)]));
  lines.add(row(['Range', _rangeDescription(report)]));
  lines.add(
    row(['Bucket size', report.bucketSize.inHours >= 24 ? 'Daily' : 'Hourly']),
  );
  lines.add('');

  lines.add(row(['SENSOR SUMMARY']));
  lines.add(
    row([
      'Metric',
      'Preferred range',
      'Average status',
      'Lowest recorded reading',
      'Average',
      'Highest recorded reading',
      'Samples',
      'First half average',
      'Second half average',
      'Trend direction (separate from status)',
    ]),
  );
  for (final metric in _metricRows(
    report,
    temperatureOnly: temperatureOnly,
  )) {
    final overall = metric.summary.overall;
    lines.add(
      row([
        metric.label,
        metric.preferredRange,
        metric.statusLabel,
        metricCell(overall.minValue, metric.unit),
        metricCell(overall.average, metric.unit),
        metricCell(overall.maxValue, metric.unit),
        overall.count,
        metricCell(metric.summary.firstHalf.average, metric.unit),
        metricCell(metric.summary.secondHalf.average, metric.unit),
        _trendText(
          metric.summary,
          unit: metric.unit,
          flatThreshold: metric.flatThreshold,
        ),
      ]),
    );
  }
  lines.add('');

  lines.add(row(['SENSOR BREAKDOWN']));
  lines.add(
    row([
      'Period',
      'Period end',
      'Pig surface temperature lowest recorded (${_degree}C)',
      'Pig surface temperature average (${_degree}C)',
      'Pig surface temperature highest recorded (${_degree}C)',
      'Pig surface temperature samples',
      if (!temperatureOnly) ...[
        'Air humidity lowest recorded (%)',
        'Air humidity average (%)',
        'Air humidity highest recorded (%)',
        'Air humidity samples',
        'Air temperature lowest recorded (${_degree}C)',
        'Air temperature average (${_degree}C)',
        'Air temperature highest recorded (${_degree}C)',
        'Air temperature samples',
      ],
    ]),
  );
  final breakdownBuckets = temperatureOnly
      ? report.buckets.where((bucket) => bucket.pigTemp.hasData)
      : report.buckets;
  for (final bucket in breakdownBuckets) {
    final bucketEnd = bucket.start.add(report.bucketSize);
    final endLabel = report.bucketSize.inHours >= 24
        ? formatReportDate(bucketEnd.subtract(const Duration(milliseconds: 1)))
        : formatReportDateTime(bucketEnd);
    lines.add(
      row([
        formatMonitoringBucketLabel(bucket.start, report.bucketSize),
        endLabel,
        metricCell(bucket.pigTemp.minValue, ''),
        metricCell(bucket.pigTemp.average, ''),
        metricCell(bucket.pigTemp.maxValue, ''),
        bucket.pigTemp.count,
        if (!temperatureOnly) ...[
          metricCell(bucket.humidity.minValue, ''),
          metricCell(bucket.humidity.average, ''),
          metricCell(bucket.humidity.maxValue, ''),
          bucket.humidity.count,
          metricCell(bucket.airTemp.minValue, ''),
          metricCell(bucket.airTemp.average, ''),
          metricCell(bucket.airTemp.maxValue, ''),
          bucket.airTemp.count,
        ],
      ]),
    );
  }
  lines.add('');

  lines.add(row(['SPRINKLER ACTIVITY']));
  if (!report.sprinklerAvailable) {
    lines.add(row(['Unavailable for this account']));
  } else if (report.sprinklerError != null) {
    lines.add(row(['Error', report.sprinklerError]));
  } else if (report.sprinkler != null) {
    final sprinkler = report.sprinkler!;
    lines.add(row(['Recorded runs', sprinkler.runs.length]));
    lines.add(row(['Applied water runs', sprinkler.appliedWaterRuns]));
    lines.add(row(['Failed runs', sprinkler.failedRuns]));
    lines.add(row(['Observed-only runs', sprinkler.observedOnlyRuns]));
    lines.add(row(['Unknown status runs', sprinkler.unknownStatusRuns]));
    lines.add(row(['Running now', sprinkler.runningRuns]));
    lines.add(row(['Scheduled', sprinkler.automaticRuns]));
    lines.add(row(['Manual', sprinkler.manualRuns]));
    lines.add(row(['Unknown mode', sprinkler.unknownModeRuns]));
    lines.add(
      row([
        'Total watering time',
        formatReportDuration(sprinkler.totalWateringDuration),
        sprinkler.totalWateringDuration.inSeconds,
      ]),
    );
    lines.add(
      row(['Watering time incomplete', sprinkler.durationIncomplete ? 'Yes' : 'No']),
    );
    lines.add(
      row(['Source', sprinkler.fromCache ? 'Offline cache' : 'Server']),
    );
    lines.add('');
    lines.add(
      row([
        'Date',
        'Start',
        'End',
        'Mode',
        'Status',
        'Duration (sec)',
        'Duration note',
        'Pig surface on (${_degree}C)',
        'Air humidity on (%)',
        'Air temperature on (${_degree}C)',
        'Pig surface off (${_degree}C)',
        'Air humidity off (%)',
        'Air temperature off (${_degree}C)',
        'Stop reason',
      ]),
    );
    for (final run in sprinkler.runs) {
      lines.add(
        row([
          formatReportDate(run.startedAt ?? run.recordedAt),
          run.startedAt == null ? '' : formatReportDateTime(run.startedAt!),
          _runEnd(run),
          _modeLabel(run.mode),
          _statusLabel(run.status),
          _runDurationSeconds(run, now: report.generatedAt),
          run.status == RunStatus.inProgress
              ? 'Still running - counted only up to the report time'
              : '',
          _fixed(run.measurements.surface),
          _fixed(run.measurements.humidity),
          _fixed(run.measurements.air),
          _fixed(run.completionMeasurements.surface),
          _fixed(run.completionMeasurements.humidity),
          _fixed(run.completionMeasurements.air),
          run.stopReason ?? '',
        ]),
      );
    }
  }
  lines.add('');

  lines.add(row(['NOTES']));
  for (final note in reportDataNotes(
    report,
    temperatureOnly: temperatureOnly,
  )) {
    lines.add(row([note]));
  }
  return lines.join('\r\n');
}

Future<Uint8List> buildMonitoringReportPdf(
  MonitoringReport report, {
  bool temperatureOnly = false,
}) async {
  final document = pw.Document();
  final dark = PdfColor.fromHex('#142433');
  final muted = PdfColor.fromHex('#43566A');
  final headerFill = PdfColor.fromHex('#EEF3F8');
  final border = PdfColor.fromHex('#DCE5EE');
  final warning = PdfColor.fromHex('#B45309');

  pw.Widget sectionTitle(String text, {String? subtitle}) => pw.Padding(
    padding: const pw.EdgeInsets.only(top: 18, bottom: 7),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          _pdfSafe(text),
          style: pw.TextStyle(
            fontSize: 14,
            fontWeight: pw.FontWeight.bold,
            color: dark,
          ),
        ),
        if (subtitle != null)
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 2),
            child: pw.Text(
              _pdfSafe(subtitle),
              style: pw.TextStyle(fontSize: 9, color: muted),
            ),
          ),
      ],
    ),
  );

  pw.Widget subsectionTitle(String text) => pw.Padding(
    padding: const pw.EdgeInsets.only(top: 10, bottom: 5),
    child: pw.Text(
      _pdfSafe(text),
      style: pw.TextStyle(
        fontSize: 10.5,
        fontWeight: pw.FontWeight.bold,
        color: dark,
      ),
    ),
  );

  pw.Widget cell(
    String text, {
    bool bold = false,
    bool alignRight = false,
    double fontSize = 9,
  }) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 4.5, vertical: 4),
    child: pw.Text(
      _pdfSafe(text),
      textAlign: alignRight ? pw.TextAlign.right : pw.TextAlign.left,
      style: pw.TextStyle(
        fontSize: fontSize,
        fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        color: dark,
        lineSpacing: 1.2,
      ),
    ),
  );

  pw.Widget table(
    List<String> headers,
    List<List<String>> rows, {
    List<num>? flex,
    double fontSize = 9,
    double headerFontSize = 9,
  }) => pw.Table(
    border: pw.TableBorder.all(color: border, width: 0.5),
    columnWidths: {
      for (var i = 0; i < headers.length; i++)
        i: flex != null && i < flex.length
            ? pw.FlexColumnWidth(flex[i].toDouble())
            : pw.FlexColumnWidth(1),
    },
    children: [
      pw.TableRow(
        repeat: true,
        decoration: pw.BoxDecoration(color: headerFill),
        children: [
          for (final h in headers)
            cell(h, bold: true, fontSize: headerFontSize),
        ],
      ),
      for (final row in rows)
        pw.TableRow(
          children: [
            for (final value in row) cell(value, fontSize: fontSize),
          ],
        ),
    ],
  );

  String numberWithUnit(double? value, String unit) =>
      value == null || !value.isFinite
      ? '--'
      : '${formatReportNumber(value)}$unit';

  String readingOrDash(double? value) =>
      value == null || !value.isFinite ? '--' : value.toStringAsFixed(1);

  final metricRows = _metricRows(report, temperatureOnly: temperatureOnly);
  final sprinkler = report.sprinkler;
  final hasPigData = report.pigTemp.hasData;
  final hasAnySelectedData = temperatureOnly ? hasPigData : report.hasSensorData;
  final breakdownBuckets = temperatureOnly
      ? report.buckets.where((bucket) => bucket.pigTemp.hasData).toList()
      : report.buckets;

  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(30),
      footer: (context) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text(
          _pdfSafe(
            'PRiSM report - page ${context.pageNumber} of ${context.pagesCount}',
          ),
          style: pw.TextStyle(fontSize: 8.5, color: muted),
        ),
      ),
      build: (context) => [
        pw.Text(
          _pdfSafe(
            temperatureOnly
                ? 'PRiSM Pig Surface Temperature Report'
                : 'PRiSM Farm Monitoring Report',
          ),
          style: pw.TextStyle(
            fontSize: 22,
            fontWeight: pw.FontWeight.bold,
            color: dark,
          ),
        ),
        pw.SizedBox(height: 4),
        pw.Text(
          _pdfSafe(
            temperatureOnly
                ? 'Pig surface temperature summary, peaks, trends, breakdown and sprinkler activity'
                : 'Pig surface temperature, air humidity, air temperature and sprinkler activity',
          ),
          style: pw.TextStyle(fontSize: 10, color: muted),
        ),
        pw.SizedBox(height: 12),
        table(
          ['Report detail', 'Value'],
          [
            ['Generated', formatReportDateTime(report.generatedAt)],
            ['Date range', _rangeDescription(report)],
            [
              'Breakdown',
              report.bucketSize.inHours >= 24 ? 'Daily' : 'Hourly',
            ],
            ['Timezone', 'Philippine Time (UTC+8)'],
            ['Data', 'Recorded farm data only'],
          ],
          flex: [1, 3],
          fontSize: 9,
        ),
        if (!hasAnySelectedData)
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 10),
            child: pw.Text(
              _pdfSafe(
                temperatureOnly
                    ? 'No valid pig surface temperature readings were found in the selected range.'
                    : 'No valid sensor readings were found in the selected range.',
              ),
              style: pw.TextStyle(fontSize: 9.5, color: warning),
            ),
          ),
        if (hasAnySelectedData) ...[
          sectionTitle(
            'Sensor summary',
            subtitle:
                'Average status uses the preferred range. Lowest and highest values are recorded readings; trend direction is reported separately.',
          ),
          table(
            [
              'Metric',
              'Preferred range',
              'Average status',
              'Lowest recorded',
              'Average',
              'Highest recorded',
              'Samples',
            ],
            [
              for (final metric in metricRows)
                [
                  metric.label,
                  metric.preferredRange,
                  metric.statusLabel,
                  numberWithUnit(metric.summary.overall.minValue, metric.unit),
                  numberWithUnit(metric.summary.overall.average, metric.unit),
                  numberWithUnit(metric.summary.overall.maxValue, metric.unit),
                  '${metric.summary.overall.count}',
                ],
            ],
            flex: [1.85, 1.35, 2.05, 1.15, 0.9, 1.2, 0.75],
            fontSize: 8.4,
            headerFontSize: 8.2,
          ),
          pw.SizedBox(height: 8),
          table(
            [
              'Metric',
              '1st half avg',
              '2nd half avg',
              'Change',
              'Trend direction',
            ],
            [
              for (final metric in metricRows)
                [
                  metric.label,
                  numberWithUnit(metric.summary.firstHalf.average, metric.unit),
                  numberWithUnit(metric.summary.secondHalf.average, metric.unit),
                  metric.summary.trendDelta == null
                      ? '--'
                      : '${metric.summary.trendDelta! > 0 ? '+' : ''}'
                            '${formatReportNumber(metric.summary.trendDelta)}'
                            '${metric.unit}',
                  _trendText(
                    metric.summary,
                    unit: metric.unit,
                    flatThreshold: metric.flatThreshold,
                  ),
                ],
            ],
            flex: [2.0, 1.1, 1.1, 0.95, 2.2],
            fontSize: 8.8,
            headerFontSize: 8.8,
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 4),
            child: pw.Text(
              _pdfSafe(
                'Trend direction only describes whether the second half averaged '
                'higher or lower than the first half. It is separate from the '
                'average status and does not by itself mean the readings are '
                'safe or dangerous.',
              ),
              style: pw.TextStyle(fontSize: 8.8, color: muted),
            ),
          ),
          sectionTitle(
            report.bucketSize.inHours >= 24
                ? 'Daily breakdown'
                : 'Hourly breakdown',
            subtitle:
                'Period average with lowest and highest recorded readings (Philippine Time)',
          ),
          if (breakdownBuckets.isEmpty)
            pw.Text(
              _pdfSafe(
                temperatureOnly
                    ? 'No pig surface temperature periods with valid readings.'
                    : 'No sensor periods with valid readings.',
              ),
              style: pw.TextStyle(fontSize: 9.5, color: muted),
            )
          else
            table(
              [
                'Period',
                'Pig surface temperature (deg C)\nlowest / average / highest',
                if (!temperatureOnly) ...[
                  'Air humidity (%)\nlowest / average / highest',
                  'Air temperature (deg C)\nlowest / average / highest',
                  'Samples\nPig surface / Air humidity / Air temperature',
                ] else
                  'Pig surface samples',
              ],
              [
                for (final bucket in breakdownBuckets)
                  [
                    formatMonitoringBucketLabel(
                      bucket.start,
                      report.bucketSize,
                    ),
                    _triplet(
                      bucket.pigTemp.minValue,
                      bucket.pigTemp.average,
                      bucket.pigTemp.maxValue,
                      _degreeC,
                    ),
                    if (!temperatureOnly) ...[
                      _triplet(
                        bucket.humidity.minValue,
                        bucket.humidity.average,
                        bucket.humidity.maxValue,
                        '%',
                      ),
                      _triplet(
                        bucket.airTemp.minValue,
                        bucket.airTemp.average,
                        bucket.airTemp.maxValue,
                        _degreeC,
                      ),
                      '${bucket.pigTemp.count} / ${bucket.humidity.count} / ${bucket.airTemp.count}',
                    ] else
                      '${bucket.pigTemp.count}',
                  ],
              ],
              flex: temperatureOnly ? [1.8, 3.1, 1.1] : [1.6, 2.2, 2.0, 2.1, 1.3],
              fontSize: 8.4,
              headerFontSize: 8.0,
            ),
        ],
        sectionTitle(
          'Sprinkler activity',
          subtitle: 'Recorded sprinkler runs clipped to the selected range',
        ),
        if (!report.sprinklerAvailable)
          pw.Text(
            _pdfSafe(
              'Sprinkler activity is unavailable because this account cannot read sprinkler history.',
            ),
            style: pw.TextStyle(fontSize: 9.5, color: muted),
          )
        else if (report.sprinklerError != null)
          pw.Text(
            _pdfSafe(
              'Sprinkler activity could not be loaded: ${report.sprinklerError}',
            ),
            style: pw.TextStyle(fontSize: 9.5, color: warning),
          )
        else if (sprinkler != null) ...[
          table(
            [
              'Recorded runs',
              'Applied water runs',
              'Failed runs',
              'Observed-only runs',
              'Unknown status runs',
              'Running now',
            ],
            [
              [
                '${sprinkler.runs.length}',
                '${sprinkler.appliedWaterRuns}',
                '${sprinkler.failedRuns}',
                '${sprinkler.observedOnlyRuns}',
                '${sprinkler.unknownStatusRuns}',
                '${sprinkler.runningRuns}',
              ],
            ],
            flex: [1.15, 1.05, 0.8, 1.05, 1.1, 0.8],
            fontSize: 8.8,
            headerFontSize: 8.4,
          ),
          pw.SizedBox(height: 6),
          table(
            [
              'Scheduled',
              'Manual',
              'Unknown mode',
              'Total watering time',
              'Source',
            ],
            [
              [
                '${sprinkler.automaticRuns}',
                '${sprinkler.manualRuns}',
                '${sprinkler.unknownModeRuns}',
                formatReportDuration(sprinkler.totalWateringDuration),
                sprinkler.fromCache ? 'Offline cache' : 'Server',
              ],
            ],
            flex: [1.0, 0.9, 1.15, 2.0, 1.15],
            fontSize: 8.8,
            headerFontSize: 8.8,
          ),
          for (final warningText in sprinklerReportWarnings(sprinkler))
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 6),
              child: pw.Text(
                _pdfSafe(warningText),
                style: pw.TextStyle(fontSize: 8.8, color: warning),
              ),
            ),
          if (sprinkler.runs.isNotEmpty) ...[
            pw.SizedBox(height: 8),
            subsectionTitle('Sprinkler run log'),
            table(
              ['Start / recorded', 'Mode', 'Status', 'Duration', 'Stop reason'],
              [
                for (final run in sprinkler.runs)
                  [
                    run.startedAt == null
                        ? 'Recorded ${formatReportDateTime(run.recordedAt)}'
                        : formatReportDateTime(run.startedAt!),
                    _modeLabel(run.mode),
                    _statusLabel(run.status),
                    _runDurationText(run, now: report.generatedAt),
                    run.stopReason ?? '--',
                  ],
              ],
              flex: [2.3, 1.0, 1.0, 1.35, 1.75],
              fontSize: 8.6,
              headerFontSize: 8.4,
            ),
            pw.SizedBox(height: 8),
            subsectionTitle('Sprinkler run sensor readings'),
            table(
              [
                'Start / recorded',
                'Pig surface ON\n(deg C)',
                'Air humidity ON\n(%)',
                'Air temperature ON\n(deg C)',
                'Pig surface OFF\n(deg C)',
                'Air humidity OFF\n(%)',
                'Air temperature OFF\n(deg C)',
              ],
              [
                for (final run in sprinkler.runs)
                  [
                    run.startedAt == null
                        ? 'Recorded ${formatReportDateTime(run.recordedAt)}'
                        : formatReportDateTime(run.startedAt!),
                    readingOrDash(run.measurements.surface),
                    readingOrDash(run.measurements.humidity),
                    readingOrDash(run.measurements.air),
                    readingOrDash(run.completionMeasurements.surface),
                    readingOrDash(run.completionMeasurements.humidity),
                    readingOrDash(run.completionMeasurements.air),
                  ],
              ],
              flex: [2.2, 1.1, 1.05, 0.95, 1.2, 1.15, 1.0],
              fontSize: 8.5,
              headerFontSize: 8.0,
            ),
          ],
        ],
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            sectionTitle('Data notes and limitations'),
            for (final note in reportDataNotes(
              report,
              temperatureOnly: temperatureOnly,
              // The PDF already renders its own no-data warning above and
              // sprinkler warnings in the sprinkler section.
              includeNoDataNote: false,
              includeSprinklerWarnings: false,
            ))
              pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 3),
                child: pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      '- ',
                      style: pw.TextStyle(fontSize: 9, color: muted),
                    ),
                    pw.Expanded(
                      child: pw.Text(
                        _pdfSafe(note),
                        style: pw.TextStyle(fontSize: 9, color: muted),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ],
    ),
  );

  return document.save();
}

String _triplet(double? min, double? average, double? max, String unit) {
  String value(double? v) =>
      v == null || !v.isFinite ? '--' : '${v.toStringAsFixed(1)}$unit';
  return '${value(min)} / ${value(average)} / ${value(max)}';
}
