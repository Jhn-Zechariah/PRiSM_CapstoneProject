import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';
import 'package:prism_app/features/monitoring/data/forecast_history_store.dart';
import 'package:prism_app/features/sprinkler/data/sprinkler_repository.dart';

/// Compares stored forecast predictions with the pig surface temperature that
/// was actually recorded 15 and 30 minutes later.
class ForecastAccuracyCard extends StatelessWidget {
  const ForecastAccuracyCard({
    super.key,
    required this.future,
    required this.onRetry,
  });

  final Future<ForecastAccuracySummary> future;
  final VoidCallback onRetry;

  static String _time(DateTime time) =>
      DateFormat('MMM d, h:mm a').format(sprinklerFarmTime(time));

  static String _temp(double? value) =>
      value == null ? '--' : '${value.toStringAsFixed(1)} \u00B0C';

  static String _error(double? value) {
    if (value == null) return '--';
    final sign = value > 0 ? '+' : '';
    return '$sign${value.toStringAsFixed(2)} \u00B0C';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return PrismCard(
      margin: const EdgeInsets.only(bottom: 16),
      accent: c.info,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: c.info.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(Icons.online_prediction, size: 18, color: c.info),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Forecast check',
                      style: PrismText.cardTitle.copyWith(color: c.textPrimary),
                    ),
                    Text(
                      'Stored forecasts vs recorded pig surface temperature',
                      style: PrismText.caption.copyWith(color: c.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          FutureBuilder<ForecastAccuracySummary>(
            future: future,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return Row(
                  children: [
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Loading forecast history...',
                        style: PrismText.bodySmall.copyWith(
                          color: c.textSecondary,
                        ),
                      ),
                    ),
                  ],
                );
              }
              if (snap.hasError) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Forecast history could not be loaded. Check your '
                      'connection and try again.',
                      style: PrismText.bodySmall.copyWith(color: c.textSecondary),
                    ),
                    const SizedBox(height: 4),
                    TextButton(
                      onPressed: onRetry,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                      ),
                      child: const Text('Retry'),
                    ),
                  ],
                );
              }
              final summary = snap.data!;
              if (summary.forecastCount == 0) {
                return Text(
                  'No stored forecasts in the last 12 hours. Forecasts are '
                  'saved whenever the Dashboard requests one, and comparisons '
                  'appear 15 and 30 minutes later when readings exist.',
                  style: PrismText.bodySmall.copyWith(color: c.textSecondary),
                );
              }

              final pending =
                  summary.forecastCount - summary.comparedForecasts;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _StatChip(
                        label: 'Forecasts',
                        value: '${summary.forecastCount}',
                      ),
                      _StatChip(
                        label: '15 min MAE',
                        value: _temp(summary.mae15),
                        footnote: summary.compared15 == 0
                            ? 'No pair yet'
                            : '${summary.compared15} compared',
                      ),
                      _StatChip(
                        label: '30 min MAE',
                        value: _temp(summary.mae30),
                        footnote: summary.compared30 == 0
                            ? 'No pair yet'
                            : '${summary.compared30} compared',
                      ),
                    ],
                  ),
                  if (!summary.hasComparisons) ...[
                    const SizedBox(height: 10),
                    Text(
                      dueMessage(pending),
                      style: PrismText.bodySmall.copyWith(
                        color: c.textSecondary,
                      ),
                    ),
                  ] else ...[
                    if (pending > 0) ...[
                      const SizedBox(height: 8),
                      Text(
                        '$pending forecast(s) are still waiting for their '
                        '+15 / +30 minute readings.',
                        style: PrismText.caption.copyWith(color: c.textMuted),
                      ),
                    ],
                    const SizedBox(height: 10),
                    for (final row in summary.rows
                        .where((row) => row.hasComparison)
                        .take(5))
                      _ComparisonRowView(
                        row: row,
                        formatTemp: _temp,
                        formatError: _error,
                        formatTime: _time,
                      ),
                    const SizedBox(height: 8),
                    Text(
                      'Error is recorded minus predicted; MAE uses the nearest '
                      'valid raw reading within 2 minutes of each target. '
                      'Only forecasts from the last 12 hours are included.',
                      style: PrismText.caption.copyWith(color: c.textMuted),
                    ),
                  ],
                  if (summary.includesSimulatedModel) ...[
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: c.warningContainer,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: c.warning.withValues(alpha: 0.30),
                        ),
                      ),
                      child: Text(
                        'Some stored forecasts came from the experimental '
                        'model trained on simulated data. Treat their accuracy '
                        'as experimental until a real-data model is trained.',
                        style: PrismText.caption.copyWith(color: c.warning),
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  static String dueMessage(int pending) => pending <= 0
      ? 'No forecast could be matched with a recorded reading.'
      : 'Waiting for recorded readings at +15 and +30 minutes for '
            '$pending forecast(s).';
}

class _StatChip extends StatelessWidget {
  const _StatChip({
    required this.label,
    required this.value,
    this.footnote,
  });

  final String label;
  final String value;
  final String? footnote;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Container(
      constraints: const BoxConstraints(minWidth: 96),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: PrismText.caption.copyWith(color: c.textSecondary)),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: c.textPrimary,
            ),
          ),
          if (footnote != null)
            Text(
              footnote!,
              style: PrismText.caption.copyWith(color: c.textMuted),
            ),
        ],
      ),
    );
  }
}

class _ComparisonRowView extends StatelessWidget {
  const _ComparisonRowView({
    required this.row,
    required this.formatTemp,
    required this.formatError,
    required this.formatTime,
  });

  final ForecastComparisonRow row;
  final String Function(double?) formatTemp;
  final String Function(double?) formatError;
  final String Function(DateTime) formatTime;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final forecast = row.forecast;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Generated ${formatTime(forecast.generatedAt)}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                  ),
                ),
              ),
              if (forecast.riskLevel != null)
                Text(
                  forecast.riskLevel!,
                  style: PrismText.caption.copyWith(color: c.textSecondary),
                ),
            ],
          ),
          const SizedBox(height: 6),
          _horizonLine(
            context,
            '15 min',
            forecast.predicted15,
            row.actual15,
            row.error15,
          ),
          const SizedBox(height: 3),
          _horizonLine(
            context,
            '30 min',
            forecast.predicted30,
            row.actual30,
            row.error30,
          ),
        ],
      ),
    );
  }

  Widget _horizonLine(
    BuildContext context,
    String horizon,
    double? predicted,
    double? actual,
    double? error,
  ) {
    final c = context.prism;
    return Row(
      children: [
        SizedBox(
          width: 48,
          child: Text(
            horizon,
            style: PrismText.caption.copyWith(
              color: c.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Expanded(
          child: Text(
            'Predicted ${formatTemp(predicted)}  \u2192  Actual ${formatTemp(actual)}',
            style: PrismText.caption.copyWith(color: c.textPrimary),
          ),
        ),
        Text(
          actual == null ? 'Not due yet / no reading' : 'Error ${formatError(error)}',
          style: PrismText.caption.copyWith(
            color: actual == null ? c.textMuted : c.textSecondary,
          ),
        ),
      ],
    );
  }
}
