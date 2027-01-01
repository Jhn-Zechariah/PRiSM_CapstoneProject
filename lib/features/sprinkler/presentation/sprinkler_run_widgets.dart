import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';

import '../data/sprinkler_repository.dart';
import '../data/sprinkler_run_history.dart';
import '../domain/sprinkler_labels.dart';
import '../domain/sprinkler_recommendation.dart';
import 'sprinkler_formatting.dart';

/// A single sprinkler run in the history list.
class SprinklerRunCard extends StatelessWidget {
  const SprinklerRunCard({
    super.key,
    required this.run,
    required this.now,
    required this.onTap,
  });

  final SprinklerRun run;
  final DateTime now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final statusTone = sprinklerRunStatusTone(run.status);
    final duration = sprinklerAppliedRunDuration(run, now: now);
    final startSurface = run.measurements.surface;
    final endSurface = run.completionMeasurements.surface;
    final change = sprinklerObservedTemperatureChange(startSurface, endSurface);
    final stopReason =
        run.status == RunStatus.interrupted || run.status == RunStatus.failed
        ? formatSprinklerStopReason(run.stopReason)
        : null;

    return PrismCard(
      key: ValueKey('sprinkler-run-card-${run.id}'),
      margin: const EdgeInsets.only(bottom: PrismSpacing.sm),
      padding: const EdgeInsets.all(PrismSpacing.md),
      onTap: onTap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: PrismSpacing.sm,
                  runSpacing: PrismSpacing.xs,
                  children: [
                    StatusPill(
                      label: sprinklerModeLabel(run.mode),
                      tone: StatusTone.neutral,
                      dense: true,
                    ),
                    StatusPill(
                      label: sprinklerStatusLabel(run.status),
                      tone: statusTone,
                      dense: true,
                    ),
                  ],
                ),
                const SizedBox(height: PrismSpacing.sm),
                Text(
                  formatSprinklerRunTimeRange(run),
                  style: PrismText.cardTitle.copyWith(
                    fontSize: 15,
                    color: c.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  duration == null
                      ? 'Duration unavailable'
                      : run.status == RunStatus.inProgress
                      ? 'Running for ${formatSprinklerDuration(duration)}'
                      : 'Duration: ${formatSprinklerDuration(duration)}',
                  style: PrismText.bodySmall.copyWith(color: c.textSecondary),
                ),
                const SizedBox(height: PrismSpacing.sm),
                Text(
                  'Pig surface temperature',
                  style: PrismText.label.copyWith(color: c.textSecondary),
                ),
                const SizedBox(height: 2),
                _TemperatureSummary(
                  start: startSurface,
                  end: endSurface,
                  change: change,
                ),
                if (stopReason != null) ...[
                  const SizedBox(height: PrismSpacing.sm),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                          Symbols.error,
                          size: 16,
                          color: c.toneFg(statusTone),
                        ),
                      ),
                      const SizedBox(width: PrismSpacing.xs),
                      Expanded(
                        child: Text(
                          stopReason,
                          style: PrismText.bodySmall.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: PrismSpacing.xs),
          Padding(
            padding: const EdgeInsets.only(top: PrismSpacing.xs),
            child: Icon(
              Symbols.chevron_right,
              size: 20,
              color: c.textMuted,
              semanticLabel: 'View run details',
            ),
          ),
        ],
      ),
    );
  }
}

class _TemperatureSummary extends StatelessWidget {
  const _TemperatureSummary({
    required this.start,
    required this.end,
    required this.change,
  });

  final double? start;
  final double? end;
  final double? change;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final valueStyle = PrismText.cardTitle.copyWith(
      fontSize: 15,
      color: c.textPrimary,
    );
    final detailStyle = PrismText.bodySmall.copyWith(
      color: c.textSecondary,
      fontWeight: FontWeight.w600,
    );
    final mutedStyle = PrismText.bodySmall.copyWith(color: c.textMuted);

    if (start != null && end != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${formatSprinklerReading(start, '°C')} \u2192 '
            '${formatSprinklerReading(end, '°C')}',
            style: valueStyle,
          ),
          if (change != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'Observed change: ${formatSprinklerObservedChange(change!)}',
                style: detailStyle,
              ),
            ),
        ],
      );
    }

    if (start != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Start: ${formatSprinklerReading(start, '°C')}',
            style: valueStyle,
          ),
          const SizedBox(height: 2),
          Text('End reading unavailable', style: mutedStyle),
        ],
      );
    }

    if (end != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('End: ${formatSprinklerReading(end, '°C')}', style: valueStyle),
          const SizedBox(height: 2),
          Text('Start reading unavailable', style: mutedStyle),
        ],
      );
    }

    return Text('Temperature readings unavailable', style: mutedStyle);
  }
}

/// Scrollable run-detail bottom sheet, opened from [SprinklerRunCard].
class SprinklerRunDetailsSheet extends StatefulWidget {
  const SprinklerRunDetailsSheet({
    super.key,
    required this.run,
    this.historyLoader,
    this.clock,
  });

  final SprinklerRun run;
  final SprinklerRunHistoryLoader? historyLoader;
  final DateTime Function()? clock;

  @override
  State<SprinklerRunDetailsSheet> createState() =>
      _SprinklerRunDetailsSheetState();
}

class _SprinklerRunDetailsSheetState extends State<SprinklerRunDetailsSheet> {
  ({DateTime start, DateTime end})? _duringRange;
  SprinklerDuringRunSummary? _duringSummary;
  bool _duringLoading = false;

  DateTime _now() => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    final range = sprinklerDuringRunRange(widget.run);
    _duringRange = range;
    if (range != null) {
      _duringLoading = true;
      unawaited(_loadDuringRun(range));
    }
  }

  Future<void> _loadDuringRun(({DateTime start, DateTime end}) range) async {
    try {
      final loader =
          widget.historyLoader ??
          (DateTime start, DateTime end) =>
              loadSprinklerRunHistory(start, end, now: _now());
      final readings = await loader(range.start, range.end);
      if (!mounted) return;
      final summary = summarizeSprinklerDuringRun(
        readings,
        start: range.start,
        end: range.end,
      );
      setState(() {
        _duringLoading = false;
        _duringSummary = summary;
      });
    } catch (error) {
      debugPrint('Sprinkler during-run history failed: $error');
      if (!mounted) return;
      setState(() {
        _duringLoading = false;
        _duringSummary = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final run = widget.run;
    final now = _now();
    final headerDate = sprinklerFarmTime(run.startedAt ?? run.recordedAt);
    final end = run.completedAt ?? run.observedOffAt;
    final duration = sprinklerAppliedRunDuration(run, now: now);
    final stopReason = formatSprinklerStopReason(run.stopReason);
    final startSurface = run.measurements.surface;
    final endSurface = run.completionMeasurements.surface;
    final change = sprinklerObservedTemperatureChange(startSurface, endSurface);

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, PrismSpacing.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          'Sprinkler Run',
                          style: PrismText.sectionTitle.copyWith(
                            color: c.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        DateFormat.yMMMMd().format(headerDate),
                        style: PrismText.bodySmall.copyWith(
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: PrismSpacing.sm),
                      StatusPill(
                        label: sprinklerStatusLabel(run.status),
                        tone: sprinklerRunStatusTone(run.status),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: PrismSpacing.sm),
                IconButton.filledTonal(
                  icon: const Icon(Symbols.close),
                  tooltip: 'Close',
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: PrismSpacing.lg),
            _SectionTitle('Run information'),
            PrismCard(
              padding: const EdgeInsets.all(PrismSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _DetailField(
                    label: 'Started at',
                    value: formatSprinklerDetailTime(
                      run.startedAt,
                      headerDate,
                      empty: 'Not recorded',
                    ),
                  ),
                  _DetailField(
                    label: 'Ended at',
                    value: formatSprinklerDetailTime(
                      end,
                      headerDate,
                      empty: 'Not recorded',
                    ),
                  ),
                  _DetailField(
                    label: 'Duration',
                    value: duration == null
                        ? 'Not available'
                        : run.status == RunStatus.inProgress
                        ? '${formatSprinklerDuration(duration)} so far'
                        : formatSprinklerDuration(duration),
                  ),
                  _DetailField(
                    label: 'Activation method',
                    value: sprinklerActivationMethodLabel(run.mode),
                  ),
                  if (stopReason != null)
                    _DetailField(label: 'Stop reason', value: stopReason),
                  if (run.status == RunStatus.observed)
                    Text(
                      'This run was observed from sensor changes; the exact '
                      'start and stop were not confirmed.',
                      style: PrismText.caption.copyWith(color: c.textMuted),
                    ),
                ],
              ),
            ),
            const SizedBox(height: PrismSpacing.lg),
            _SectionTitle(
              'Pig surface temperature',
              caption: 'Pen-level reading from the thermal sensor.',
            ),
            PrismCard(
              padding: const EdgeInsets.all(PrismSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _ReadingBlock(
                    label: 'Sensor readings around sprinkler activation',
                    value: startSurface,
                    unavailableLabel: 'Activation reading unavailable',
                  ),
                  Divider(height: PrismSpacing.xl, color: c.border),
                  _DuringRunBlock(
                    loading: _duringLoading,
                    supported: _duringRange != null,
                    inProgress: run.status == RunStatus.inProgress,
                    summary: _duringSummary,
                  ),
                  Divider(height: PrismSpacing.xl, color: c.border),
                  _ReadingBlock(
                    label: 'Sensor readings around sprinkler shutdown',
                    value: endSurface,
                    unavailableLabel: 'Shutdown reading unavailable',
                  ),
                  Divider(height: PrismSpacing.xl, color: c.border),
                  Text(
                    'Observed change (calculated)',
                    style: PrismText.label.copyWith(color: c.textSecondary),
                  ),
                  const SizedBox(height: 2),
                  if (change != null)
                    Text(
                      '${formatSprinklerObservedChange(change)} \u00B7 '
                      '${sprinklerTemperatureDirection(change)}',
                      style: PrismText.cardTitle.copyWith(
                        fontSize: 18,
                        color: c.textPrimary,
                      ),
                    )
                  else
                    Text(
                      'Observed change unavailable',
                      style: PrismText.bodySmall.copyWith(color: c.textMuted),
                    ),
                  const SizedBox(height: PrismSpacing.sm),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(PrismSpacing.sm),
                    decoration: BoxDecoration(
                      color: c.surfaceAlt,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      'These readings show the observed temperature change '
                      'during the sprinkler run. Other environmental factors '
                      'may also affect temperature.',
                      style: PrismText.bodySmall.copyWith(
                        color: c.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(height: PrismSpacing.sm),
                  Text(
                    'Readings are the latest sensor samples recorded within '
                    '30 seconds before activation or shutdown, not exact '
                    'measurements at those moments.',
                    style: PrismText.caption.copyWith(color: c.textMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(height: PrismSpacing.lg),
            _SectionTitle('Air conditions'),
            PrismCard(
              padding: const EdgeInsets.all(PrismSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _AirMetric(
                    title: 'Air temperature',
                    start: run.measurements.air,
                    end: run.completionMeasurements.air,
                    unit: '°C',
                  ),
                  Divider(height: PrismSpacing.xl, color: c.border),
                  _AirMetric(
                    title: 'Air humidity',
                    start: run.measurements.humidity,
                    end: run.completionMeasurements.humidity,
                    unit: '%',
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, {this.caption});

  final String title;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: PrismSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: PrismText.cardTitle.copyWith(color: c.textPrimary),
          ),
          if (caption != null) ...[
            const SizedBox(height: 2),
            Text(
              caption!,
              style: PrismText.caption.copyWith(color: c.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

class _DetailField extends StatelessWidget {
  const _DetailField({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Padding(
      padding: const EdgeInsets.only(bottom: PrismSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: PrismText.caption.copyWith(color: c.textMuted)),
          const SizedBox(height: 1),
          Text(value, style: PrismText.body.copyWith(color: c.textPrimary)),
        ],
      ),
    );
  }
}

class _ReadingBlock extends StatelessWidget {
  const _ReadingBlock({
    required this.label,
    required this.value,
    required this.unavailableLabel,
  });

  final String label;
  final double? value;
  final String unavailableLabel;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: PrismText.label.copyWith(color: c.textSecondary)),
        const SizedBox(height: 3),
        if (value == null)
          Text(
            unavailableLabel,
            style: PrismText.bodySmall.copyWith(color: c.textMuted),
          )
        else
          Text(
            formatSprinklerReading(value, '°C'),
            style: PrismText.cardTitle.copyWith(
              fontSize: 20,
              color: c.textPrimary,
            ),
          ),
      ],
    );
  }
}

class _DuringRunBlock extends StatelessWidget {
  const _DuringRunBlock({
    required this.loading,
    required this.supported,
    required this.inProgress,
    required this.summary,
  });

  final bool loading;
  final bool supported;
  final bool inProgress;
  final SprinklerDuringRunSummary? summary;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final muted = PrismText.bodySmall.copyWith(color: c.textMuted);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'During sprinkler operation',
          style: PrismText.label.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: 3),
        if (!supported)
          Text(
            inProgress
                ? 'During-run readings are not available until the run ends.'
                : 'During-run readings unavailable.',
            style: muted,
          )
        else if (loading)
          Row(
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: c.primary,
                ),
              ),
              const SizedBox(width: PrismSpacing.sm),
              Expanded(
                child: Text(
                  'Loading during-run readings…',
                  style: PrismText.bodySmall.copyWith(color: c.textSecondary),
                ),
              ),
            ],
          )
        else if (summary case final s?)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Average: ${formatSprinklerReading(s.average, '°C')}',
                style: PrismText.cardTitle.copyWith(
                  fontSize: 15,
                  color: c.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Range: ${s.minimum.toStringAsFixed(1)}\u2013'
                '${s.maximum.toStringAsFixed(1)}°C',
                style: PrismText.body.copyWith(color: c.textSecondary),
              ),
              const SizedBox(height: 2),
              Text(
                'Samples: ${s.sampleCount}',
                style: PrismText.bodySmall.copyWith(color: c.textSecondary),
              ),
            ],
          )
        else
          Text('During-run readings unavailable.', style: muted),
      ],
    );
  }
}

class _AirMetric extends StatelessWidget {
  const _AirMetric({
    required this.title,
    required this.start,
    required this.end,
    required this.unit,
  });

  final String title;
  final double? start;
  final double? end;
  final String unit;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: PrismText.label.copyWith(color: c.textPrimary)),
        const SizedBox(height: PrismSpacing.sm),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _AirValue(
                label: 'Around activation',
                value: formatSprinklerReading(start, unit),
                unavailable: start == null,
              ),
            ),
            const SizedBox(width: PrismSpacing.sm),
            Expanded(
              child: _AirValue(
                label: 'Around shutdown',
                value: formatSprinklerReading(end, unit),
                unavailable: end == null,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _AirValue extends StatelessWidget {
  const _AirValue({
    required this.label,
    required this.value,
    required this.unavailable,
  });

  final String label;
  final String value;
  final bool unavailable;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: PrismText.caption.copyWith(color: c.textMuted)),
        const SizedBox(height: 1),
        Text(
          unavailable ? 'Unavailable' : value,
          style: (unavailable ? PrismText.bodySmall : PrismText.body).copyWith(
            color: unavailable ? c.textMuted : c.textPrimary,
          ),
        ),
      ],
    );
  }
}
