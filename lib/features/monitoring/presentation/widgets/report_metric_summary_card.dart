import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';
import 'package:prism_app/features/monitoring/data/monitoring_report_export.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_thresholds.dart';

/// Report summary card that keeps preferred-range status separate from the
/// descriptive trend direction.
class ReportMetricSummaryCard extends StatelessWidget {
  const ReportMetricSummaryCard({
    super.key,
    required this.title,
    required this.icon,
    required this.accent,
    required this.summary,
    required this.formatValue,
    required this.unit,
    required this.preferredLow,
    required this.preferredHigh,
  });

  final String title;
  final IconData icon;
  final Color accent;
  final MetricSummary summary;
  final String Function(double?) formatValue;
  final String unit;
  final double preferredLow;
  final double preferredHigh;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final overall = summary.overall;
    final rangeStatus = monitoringAverageStatus(
      overall.average,
      low: preferredLow,
      high: preferredHigh,
    );
    final statusLabel = rangeStatus == null
        ? 'No valid readings'
        : monitoringAverageStatusLabel(rangeStatus);
    final statusTone = rangeStatus == null
        ? StatusTone.neutral
        : rangeStatus == MonitoringRangeStatus.inRange
        ? StatusTone.success
        : StatusTone.danger;
    final direction = monitoringTrendDirection(
      firstHalfAverage: summary.firstHalf.average,
      secondHalfAverage: summary.secondHalf.average,
      unit: unit,
    );
    final trendLabel = reportMetricTrendText(
      summary,
      unit: unit,
      flatThreshold: monitoringFlatThreshold(unit),
    );
    final trendIcon = switch (direction) {
      TrendDirection.rising => Icons.trending_up,
      TrendDirection.falling => Icons.trending_down,
      TrendDirection.stable => Icons.trending_flat,
      TrendDirection.unavailable => Icons.remove,
    };
    final preferredText = monitoringPreferredRangeText(
      preferredLow,
      preferredHigh,
      unit,
    );

    return Semantics(
      container: true,
      label:
          '$title. $statusLabel ($preferredText). '
          'Average ${formatValue(overall.average)}, lowest recorded '
          '${formatValue(overall.minValue)}, highest recorded '
          '${formatValue(overall.maxValue)}. Trend direction: $trendLabel.',
      child: PrismCard(
        accent: accent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 20, color: accent),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: PrismText.cardTitle.copyWith(
                          fontSize: 17,
                          color: c.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        overall.hasData
                            ? 'Based on ${overall.count} valid readings'
                            : 'No valid readings in this range',
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.35,
                          color: c.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: c.surfaceAlt,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Icon(
                          Icons.flag_outlined,
                          size: 16,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          'Preferred range: $preferredText',
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 1.35,
                            fontWeight: FontWeight.w600,
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  StatusPill(
                    label: statusLabel,
                    tone: statusTone,
                    icon: rangeStatus == MonitoringRangeStatus.inRange
                        ? Icons.check_circle
                        : rangeStatus == null
                        ? Icons.info_outline
                        : Icons.warning_amber_rounded,
                    dense: true,
                  ),
                ],
              ),
            ),
            if (overall.hasData) ...[
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  // Narrow phones get a full-width average tile with the
                  // lowest and highest recorded readings side by side below it
                  // so the numbers never have to shrink or collide.
                  final compact = constraints.maxWidth < 290;
                  final averageTile = _SummaryStat(
                    label: 'Average',
                    value: formatValue(overall.average),
                    valueColor: accent,
                    highlighted: true,
                    accent: accent,
                  );
                  final lowestTile = _SummaryStat(
                    label: 'Lowest recorded',
                    value: formatValue(overall.minValue),
                    valueColor: c.textPrimary,
                  );
                  final highestTile = _SummaryStat(
                    label: 'Highest recorded',
                    value: formatValue(overall.maxValue),
                    valueColor: c.textPrimary,
                  );
                  if (compact) {
                    return Column(
                      children: [
                        averageTile,
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(child: lowestTile),
                            const SizedBox(width: 8),
                            Expanded(child: highestTile),
                          ],
                        ),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: averageTile),
                      const SizedBox(width: 8),
                      Expanded(child: lowestTile),
                      const SizedBox(width: 8),
                      Expanded(child: highestTile),
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.surfaceAlt,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: c.info.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(trendIcon, size: 16, color: c.info),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Trend over this period',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                trendLabel,
                                style: TextStyle(
                                  fontSize: 14,
                                  height: 1.3,
                                  fontWeight: FontWeight.w700,
                                  color: c.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      summary.trendDelta == null
                          ? 'Trend needs valid readings in both halves of the '
                                'range.'
                          : 'First-half average '
                                '${formatValue(summary.firstHalf.average)} '
                                '\u2192 second-half average '
                                '${formatValue(summary.secondHalf.average)}',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      'This shows how the values changed over time only. It is '
                      'not a health status; use the status above to compare '
                      'the average with the preferred range.',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: c.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SummaryStat extends StatelessWidget {
  const _SummaryStat({
    required this.label,
    required this.value,
    required this.valueColor,
    this.highlighted = false,
    this.accent,
  });

  final String label;
  final String value;
  final Color valueColor;
  final bool highlighted;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final tint = accent ?? c.info;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: highlighted ? tint.withValues(alpha: 0.09) : c.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: highlighted ? tint.withValues(alpha: 0.28) : c.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.25,
              fontWeight: FontWeight.w600,
              color: highlighted ? tint : c.textSecondary,
            ),
          ),
          const SizedBox(height: 5),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: PrismText.metricValueSmall.copyWith(
                fontSize: 22,
                color: valueColor,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
