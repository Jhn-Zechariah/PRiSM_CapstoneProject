import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';
import 'package:prism_app/features/monitoring/data/monitoring_report_export.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_thresholds.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_time.dart';

class _TrendSeries {
  const _TrendSeries({
    required this.label,
    required this.shortLabel,
    required this.unit,
    required this.low,
    required this.high,
    required this.color,
    required this.summary,
    required this.select,
  });

  final String label;
  final String shortLabel;
  final String unit;
  final double low;
  final double high;
  final Color color;
  final MetricSummary summary;
  final MetricAggregate Function(ReportBucket) select;
}

class _TrendPoint {
  const _TrendPoint(this.time, this.aggregate);

  final DateTime time;
  final MetricAggregate aggregate;
}

/// Compact trend chart built only from the report's recorded buckets.
class ReportTrendChart extends StatefulWidget {
  const ReportTrendChart({
    super.key,
    required this.report,
    this.temperatureOnly = false,
  });

  final MonitoringReport report;
  final bool temperatureOnly;

  @override
  State<ReportTrendChart> createState() => _ReportTrendChartState();
}

class _ReportTrendChartState extends State<ReportTrendChart> {
  int _metricIndex = 0;
  bool _showTable = false;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final report = widget.report;
    final series = <_TrendSeries>[
      _TrendSeries(
        label: 'Pig surface temperature',
        shortLabel: 'Pig surface',
        unit: '\u00B0C',
        low: MonitoringThresholds.pigTempLow,
        high: MonitoringThresholds.pigTempHigh,
        color: c.pigTemp,
        summary: report.pigTemp,
        select: (bucket) => bucket.pigTemp,
      ),
      if (!widget.temperatureOnly) ...[
        _TrendSeries(
          label: 'Air humidity',
          shortLabel: 'Humidity',
          unit: '%',
          low: MonitoringThresholds.humidityLow,
          high: MonitoringThresholds.humidityHigh,
          color: c.humidity,
          summary: report.humidity,
          select: (bucket) => bucket.humidity,
        ),
        _TrendSeries(
          label: 'Air temperature',
          shortLabel: 'Air temp',
          unit: '\u00B0C',
          low: MonitoringThresholds.airTempLow,
          high: MonitoringThresholds.airTempHigh,
          color: c.airTemp,
          summary: report.airTemp,
          select: (bucket) => bucket.airTemp,
        ),
      ],
    ];
    final selectedIndex = _metricIndex.clamp(0, series.length - 1);
    final selected = series[selectedIndex];
    final daily = report.bucketSize.inHours >= 24;
    final points = <_TrendPoint>[
      for (final bucket in report.buckets)
        if (selected.select(bucket).hasData)
          _TrendPoint(bucket.start, selected.select(bucket)),
    ];
    final rangeStatus = monitoringAverageStatus(
      selected.summary.overall.average,
      low: selected.low,
      high: selected.high,
    );
    final statusText = rangeStatus == null
        ? 'No valid readings'
        : monitoringAverageStatusLabel(rangeStatus);
    final trendText = reportMetricTrendText(
      selected.summary,
      unit: selected.unit,
      flatThreshold: monitoringFlatThreshold(selected.unit),
    );
    final description =
        '${selected.label} trend from ${points.length} recorded '
        '${daily ? 'daily' : 'hourly'} period averages. '
        'Preferred range ${monitoringPreferredRangeText(selected.low, selected.high, selected.unit)}. '
        '$statusText. Trend direction: $trendText.';

    return PrismCard(
      margin: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: selected.color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.show_chart, size: 19, color: selected.color),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Recorded trend',
                      style: PrismText.cardTitle.copyWith(
                        fontSize: 17,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${daily ? 'Daily' : 'Hourly'} averages from recorded '
                      'readings \u00B7 Philippine Time',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (series.length > 1) ...[
            const SizedBox(height: 12),
            PrismSegmentedTabs(
              tabs: [for (final item in series) item.shortLabel],
              selectedIndex: selectedIndex,
              onTabSelected: (index) => setState(() {
                _metricIndex = index;
              }),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: selected.color,
                  shape: BoxShape.circle,
                ),
              ),
              Text(
                'Preferred range '
                '${monitoringPreferredRangeText(selected.low, selected.high, selected.unit)}',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                  color: c.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: Tooltip(
              message: _showTable
                  ? 'Show trend chart'
                  : 'Show recorded period values as a table',
              child: TextButton.icon(
                onPressed: () => setState(() => _showTable = !_showTable),
                icon: Icon(
                  _showTable ? Icons.show_chart : Icons.table_rows_outlined,
                  size: 16,
                ),
                label: Text(_showTable ? 'Chart view' : 'Table view'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(0, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  foregroundColor: c.info,
                  textStyle: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
          if (points.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'No recorded ${daily ? 'daily' : 'hourly'} periods with valid '
                '${selected.shortLabel.toLowerCase()} readings in this range.',
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.4,
                  color: c.textSecondary,
                ),
              ),
            )
          else if (_showTable)
            _TrendTable(
              points: points,
              metric: selected,
              bucketSize: report.bucketSize,
            )
          else
            Semantics(
              container: true,
              label: description,
              hint:
                  'Use Table view for exact period averages, minimums and '
                  'maximums.',
              excludeSemantics: true,
              child: SizedBox(
                height: 220,
                width: double.infinity,
                child: CustomPaint(
                  painter: _ReportTrendPainter(
                    points: points,
                    metric: selected,
                    bucketSize: report.bucketSize,
                    rangeStart: report.range.start,
                    rangeEnd: report.range.endExclusive,
                    isDark: Theme.of(context).brightness == Brightness.dark,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TrendTable extends StatelessWidget {
  const _TrendTable({
    required this.points,
    required this.metric,
    required this.bucketSize,
  });

  final List<_TrendPoint> points;
  final _TrendSeries metric;
  final Duration bucketSize;

  String _format(DateTime time) =>
      formatMonitoringBucketLabel(time, bucketSize);

  String _value(double? value) => value == null || !value.isFinite
      ? '--'
      : '${value.toStringAsFixed(1)}${metric.unit}';

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final headerStyle = TextStyle(
      fontSize: 12.5,
      fontWeight: FontWeight.w700,
      color: c.textSecondary,
    );
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: c.border),
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            color: c.surfaceAlt,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
            child: Row(
              children: [
                Expanded(flex: 3, child: Text('Period', style: headerStyle)),
                Expanded(
                  flex: 2,
                  child: Text(
                    'Average (${metric.unit})',
                    textAlign: TextAlign.end,
                    style: headerStyle,
                  ),
                ),
                Expanded(
                  flex: 3,
                  child: Text(
                    'Recorded min\u2013max (${metric.unit})',
                    textAlign: TextAlign.end,
                    style: headerStyle,
                  ),
                ),
                Expanded(
                  flex: 1,
                  child: Text(
                    'N',
                    textAlign: TextAlign.end,
                    style: headerStyle,
                  ),
                ),
              ],
            ),
          ),
          for (var i = 0; i < points.length; i++) ...[
            if (i > 0) Divider(height: 1, color: c.border),
            Semantics(
              container: true,
              label:
                  '${_format(points[i].time)}: average '
                  '${_value(points[i].aggregate.average)}, minimum '
                  '${_value(points[i].aggregate.minValue)}, maximum '
                  '${_value(points[i].aggregate.maxValue)}, '
                  '${points[i].aggregate.count} samples.',
              excludeSemantics: true,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Text(
                        _format(points[i].time),
                        style: TextStyle(fontSize: 12.5, color: c.textPrimary),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: Text(
                          _value(points[i].aggregate.average),
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: Text(
                          '${_value(points[i].aggregate.minValue)} \u2013 '
                          '${_value(points[i].aggregate.maxValue)}',
                          style: TextStyle(fontSize: 12.5, color: c.textMuted),
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 1,
                      child: Text(
                        '${points[i].aggregate.count}',
                        textAlign: TextAlign.end,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: c.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ReportTrendPainter extends CustomPainter {
  _ReportTrendPainter({
    required this.points,
    required this.metric,
    required this.bucketSize,
    required this.rangeStart,
    required this.rangeEnd,
    required this.isDark,
  });

  final List<_TrendPoint> points;
  final _TrendSeries metric;
  final Duration bucketSize;
  final DateTime rangeStart;
  final DateTime rangeEnd;
  final bool isDark;

  static const _left = 54.0;
  static const _right = 14.0;
  static const _top = 14.0;
  static const _bottom = 32.0;

  double _niceStep(double raw, String unit) {
    final candidates = unit == '%'
        ? const [1.0, 2.0, 5.0, 10.0, 20.0, 25.0]
        : const [0.5, 1.0, 2.0, 5.0, 10.0];
    for (final candidate in candidates) {
      if (candidate >= raw) return candidate;
    }
    return raw;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTRB(
      _left,
      _top,
      math.max(_left + 1, size.width - _right),
      math.max(_top + 1, size.height - _bottom),
    );
    var low = metric.low;
    var high = metric.high;
    for (final point in points) {
      final aggregate = point.aggregate;
      if (aggregate.average != null) {
        low = math.min(low, aggregate.average!);
        high = math.max(high, aggregate.average!);
      }
      if (aggregate.minValue != null) {
        low = math.min(low, aggregate.minValue!);
      }
      if (aggregate.maxValue != null) {
        high = math.max(high, aggregate.maxValue!);
      }
    }
    if (high <= low) high = low + 1;
    final rawStep = (high - low) / 4;
    final step = _niceStep(rawStep, metric.unit);
    final axisLow = ((low / step).floor() * step).toDouble();
    final axisHigh = ((high / step).ceil() * step).toDouble();
    final axisSpan = math.max(axisHigh - axisLow, step);

    double y(double value) =>
        plot.bottom -
        plot.height * ((value - axisLow) / axisSpan).clamp(0.0, 1.0);
    final totalMs = rangeEnd.difference(rangeStart).inMilliseconds;
    double x(DateTime time) {
      if (totalMs <= 0) return plot.center.dx;
      final ms = time.difference(rangeStart).inMilliseconds;
      return plot.left + plot.width * (ms / totalMs).clamp(0.0, 1.0);
    }

    void label(String text, Offset offset, {double align = 0}) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: isDark
                ? Colors.white.withValues(alpha: 0.82)
                : const Color(0xFF3B4A5A),
          ),
        ),
        textDirection: ui.TextDirection.ltr,
      )..layout();
      painter.paint(canvas, offset - Offset(painter.width * align, 0));
    }

    final grid = Paint()
      ..color = isDark
          ? Colors.white.withValues(alpha: 0.08)
          : Colors.grey.withValues(alpha: 0.25)
      ..strokeWidth = 1;

    // Preferred range band.
    final bandTop = y(metric.high);
    final bandBottom = y(metric.low);
    canvas.drawRect(
      Rect.fromLTRB(plot.left, bandTop, plot.right, bandBottom),
      Paint()..color = metric.color.withValues(alpha: isDark ? 0.16 : 0.10),
    );
    final bandEdge = Paint()
      ..color = metric.color.withValues(alpha: 0.45)
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(plot.left, bandTop),
      Offset(plot.right, bandTop),
      bandEdge,
    );
    canvas.drawLine(
      Offset(plot.left, bandBottom),
      Offset(plot.right, bandBottom),
      bandEdge,
    );

    // Horizontal grid and y labels with units.
    final stepCount = ((axisHigh - axisLow) / step).round();
    final ticks = stepCount.clamp(2, 6);
    for (var i = 0; i <= ticks; i++) {
      final value = axisLow + (axisHigh - axisLow) * i / ticks;
      final gy = y(value);
      canvas.drawLine(Offset(plot.left, gy), Offset(plot.right, gy), grid);
      final text = value == value.roundToDouble()
          ? '${value.round()}${metric.unit}'
          : '${value.toStringAsFixed(1)}${metric.unit}';
      label(text, Offset(plot.left - 7, gy - 8), align: 1);
    }

    // X labels, aligned with the same Philippine Time range shown in the
    // report period banner and exports.
    final xTicks = plot.width < 190 ? 2 : 3;
    final span = rangeEnd.difference(rangeStart);
    for (var i = 0; i <= xTicks; i++) {
      final gx = plot.left + plot.width * i / xTicks;
      canvas.drawLine(Offset(gx, plot.top), Offset(gx, plot.bottom), grid);
      final time = i == xTicks
          ? rangeEnd
          : rangeStart.add(Duration(milliseconds: totalMs * i ~/ xTicks));
      final text = formatMonitoringAxisTime(time, span);
      label(text, Offset(gx, plot.bottom + 8), align: i / xTicks);
    }

    // Line with gaps where periods are missing.
    final line = Paint()
      ..color = metric.color
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path();
    Offset? previous;
    DateTime? previousTime;
    for (var i = 0; i < points.length; i++) {
      final point = points[i];
      final displayTime = point.time.add(bucketSize ~/ 2);
      final offset = Offset(x(displayTime), y(point.aggregate.average!));
      final gap =
          previous == null ||
          previousTime == null ||
          point.time.difference(previousTime) > bucketSize * 1.8;
      if (gap) {
        path.moveTo(offset.dx, offset.dy);
      } else {
        path.lineTo(offset.dx, offset.dy);
      }
      previous = offset;
      previousTime = point.time;
    }
    canvas.drawPath(path, line);
    final dot = Paint()..color = metric.color;
    for (final point in points) {
      final displayTime = point.time.add(bucketSize ~/ 2);
      final offset = Offset(x(displayTime), y(point.aggregate.average!));
      canvas.drawCircle(offset, points.length == 1 ? 4 : 2.5, dot);
    }

    if (points.isEmpty) {
      final painter = TextPainter(
        text: TextSpan(
          text: 'No recorded readings',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: isDark
                ? Colors.white.withValues(alpha: 0.72)
                : const Color(0xFF3B4A5A),
          ),
        ),
        textDirection: ui.TextDirection.ltr,
      )..layout();
      painter.paint(
        canvas,
        Offset(
          plot.left + (plot.width - painter.width) / 2,
          plot.top + (plot.height - painter.height) / 2,
        ),
      );
    }
  }

  @override
  bool shouldRepaint(_ReportTrendPainter old) =>
      old.points != points ||
      old.metric != metric ||
      old.rangeStart != rangeStart ||
      old.rangeEnd != rangeEnd ||
      old.isDark != isDark;
}
