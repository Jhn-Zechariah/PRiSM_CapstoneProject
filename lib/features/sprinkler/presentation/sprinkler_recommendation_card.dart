import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:prism_app/core/widgets/snackbar.dart';

import '../domain/sprinkler_recommendation.dart';
import 'sprinkler_controller.dart';
import 'sprinkler_formatting.dart';

class SprinklerRecommendationCard extends StatelessWidget {
  const SprinklerRecommendationCard({
    super.key,
    required this.controller,
    required this.decorationFor,
  });

  final SprinklerController controller;
  final BoxDecoration Function(Color) decorationFor;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final advice = controller.advice;
      final dark = Theme.of(context).brightness == Brightness.dark;
      final secondary = dark ? Colors.white70 : const Color(0xFF595959);
      final muted = dark ? Colors.grey.shade300 : Colors.grey.shade700;
      final (icon, accent) = switch (advice?.action) {
        AdviceAction.none || AdviceAction.recovered => (
          Symbols.check_circle,
          dark ? Colors.green.shade300 : Colors.green.shade800,
        ),
        AdviceAction.monitor || AdviceAction.assessCooling => (
          Symbols.visibility,
          dark ? Colors.amber.shade300 : Colors.amber.shade900,
        ),
        AdviceAction.spray => (
          Symbols.water_drop,
          dark ? Colors.orange.shade300 : Colors.orange.shade900,
        ),
        AdviceAction.spraying => (
          Symbols.sprinkler,
          Theme.of(context).colorScheme.primary,
        ),
        AdviceAction.wait || AdviceAction.checkDryness => (
          Symbols.schedule,
          Theme.of(context).colorScheme.primary,
        ),
        AdviceAction.ventilation => (
          Symbols.air,
          dark ? Colors.orange.shade300 : Colors.orange.shade900,
        ),
        AdviceAction.inspect => (
          Symbols.warning,
          dark ? Colors.red.shade300 : Colors.red.shade800,
        ),
        _ => (Symbols.sensors_off, muted),
      };
      final countdownPrimary = advice?.action == AdviceAction.wait;
      final isInspection = advice?.action == AdviceAction.inspect;
      final wait = advice?.waitRemaining;
      final running = advice?.runRemaining;
      final minimum = advice?.minimumSprayMinutes;
      final maximum = advice?.maximumSprayMinutes;

      return Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        decoration: decorationFor(accent),
        child: DefaultTextStyle.merge(
          style: TextStyle(fontSize: 13, color: secondary),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, size: 16, color: accent),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Sprinkler Recommendation',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (advice == null) ...[
                if (controller.policyError)
                  const Text('Unable to load sprinkler guidance.')
                else
                  const LinearProgressIndicator(),
                const SizedBox(height: 12),
              ] else ...[
                Text(
                  advice.condition,
                  style: TextStyle(color: accent, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  advice.title,
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
                if (countdownPrimary && wait != null)
                  Text(
                    formatSprinklerCountdown(wait),
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      color: accent,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                const SizedBox(height: 4),
                Text(advice.reason),
                if (minimum != null && maximum != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    minimum == maximum
                        ? 'Suggested duration · $minimum minute${minimum == 1 ? '' : 's'}'
                        : 'Suggested duration · $minimum–$maximum minutes',
                    style: TextStyle(
                      color: accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (isInspection && advice.isRunning) ...[
                  const SizedBox(height: 6),
                  const Text('Sprinkler is running.'),
                ],
                if (running != null && (advice.isRunning || isInspection))
                  Text(
                    'Remaining operating time · ${formatSprinklerCountdown(running)}',
                  ),
                if (!advice.isRunning) ...[
                  const SizedBox(height: 8),
                  Text(
                    advice.lastCompletion == null
                        ? 'Last sprinkling · Unavailable'
                        : '${advice.lastStopObserved ? 'Sprinkler seen OFF' : 'Last sprinkling completed'} · ${formatSprinklerTime(advice.lastCompletion, date: true)}',
                  ),
                ],
                if (advice.intervalMinutes != null &&
                    (advice.isRunning ||
                        (wait != null &&
                            wait > Duration.zero &&
                            advice.reassessAt != null))) ...[
                  const SizedBox(height: 8),
                  Text('Reassessment interval · ${advice.intervalMinutes} min'),
                  Text(
                    advice.isRunning
                        ? 'Next reassessment · After the sprinkler stops'
                        : 'Next reassessment · ${formatSprinklerTime(advice.reassessAt, date: true)}',
                  ),
                ],
                if (advice.action == AdviceAction.checkDryness)
                  FilledButton.tonal(
                    onPressed: controller.savingDryness
                        ? null
                        : () async {
                            try {
                              await controller.confirmDry();
                            } catch (_) {
                              if (!context.mounted) return;
                              CustomSnackbar.show(
                                context: context,
                                message:
                                    'Could not confirm dryness. Check the current cycle and connection.',
                                isError: true,
                              );
                            }
                          },
                    child: Text(
                      controller.savingDryness ? 'Confirming…' : 'Pig Is Dry',
                    ),
                  ),
                if (controller.cycleError &&
                    advice.action == AdviceAction.unavailable)
                  TextButton(
                    onPressed: controller.retry,
                    child: const Text('Retry history sync'),
                  ),
                Theme(
                  data: Theme.of(
                    context,
                  ).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    key: const PageStorageKey(
                      'sprinkler-recommendation-details',
                    ),
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(bottom: 12),
                    expandedCrossAxisAlignment: CrossAxisAlignment.start,
                    title: const Text('View Details'),
                    children: [
                      Text(
                        'Ambient temperature · ${formatSprinklerReading(advice.measurements.air, '°C')}',
                      ),
                      Text(
                        'Relative humidity · ${formatSprinklerReading(advice.measurements.humidity, '%')}',
                      ),
                      Text(
                        'Pig body surface temperature · ${formatSprinklerReading(advice.measurements.surface, '°C')}',
                      ),
                      Text('THI · ${formatSprinklerReading(advice.thi, '')}'),
                      Text(
                        'Environmental risk · ${advice.risk == null ? 'Unavailable' : sprinklerRiskLabel(advice.risk!)}',
                      ),
                      Text(
                        '${advice.lastStopObserved ? 'OFF observed' : 'Last completion'} · ${formatSprinklerTime(advice.lastCompletion, date: true)}',
                      ),
                      const SizedBox(height: 6),
                      Text(advice.reason),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}
