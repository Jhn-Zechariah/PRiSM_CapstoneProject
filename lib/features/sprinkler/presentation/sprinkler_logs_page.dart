import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:prism_app/core/widgets/app_top_bar.dart';

import '../data/sprinkler_repository.dart';
import '../domain/sprinkler_recommendation.dart';
import 'sprinkler_controller.dart';
import 'sprinkler_formatting.dart';

class SprinklerLogsPage extends StatefulWidget {
  const SprinklerLogsPage({super.key, required this.controller});

  final SprinklerController controller;

  @override
  State<SprinklerLogsPage> createState() => _SprinklerLogsPageState();
}

class _SprinklerLogsPageState extends State<SprinklerLogsPage> {
  static const _pageSize = 50;
  DateTime? _dateFilter;
  int _limit = _pageSize;
  bool _moreAvailable = false;
  bool _offline = false;
  bool _historyError = false;
  List<SprinklerRun>? _history;
  StreamSubscription<SprinklerRead<List<SprinklerRun>>>? _historySub;
  int _historyVersion = 0;

  SprinklerController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _watchHistory();
  }

  void _watchHistory() {
    final version = ++_historyVersion;
    _historySub?.cancel();
    final date = _dateFilter;
    _historySub = _controller.repository
        .watchRuns(
          from: date,
          until: date?.add(const Duration(days: 1)),
          limit: date == null ? _limit : null,
        )
        .listen(
          (result) {
            if (!mounted || version != _historyVersion) return;
            setState(() {
              _offline = result.fromCache;
              _historyError = false;
              _history = result.value;
              _moreAvailable =
                  date == null && (result.value?.length ?? 0) >= _limit;
            });
          },
          onError: (Object error) {
            if (!mounted || version != _historyVersion) return;
            debugPrint('Sprinkler history stream failed: $error');
            setState(() {
              _historyError = true;
              _history = null;
            });
          },
        );
  }

  Future<void> _chooseDate() async {
    final farmToday = sprinklerFarmTime(DateTime.now());
    final currentFilter = _dateFilter;
    final farmSelected = currentFilter == null
        ? farmToday
        : sprinklerFarmTime(currentFilter);
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(farmToday.year, farmToday.month, farmToday.day),
      initialDate: DateTime(
        farmSelected.year,
        farmSelected.month,
        farmSelected.day,
      ),
    );
    if (!mounted || picked == null) return;
    _setDate(
      sprinklerFarmDayStart(
        DateTime.utc(picked.year, picked.month, picked.day),
      ),
    );
  }

  void _setDate(DateTime? date) {
    setState(() {
      _dateFilter = date;
      _limit = _pageSize;
      _history = null;
      _historyError = false;
      _moreAvailable = false;
    });
    _watchHistory();
  }

  void _retry() {
    setState(() {
      _historyError = false;
      _offline = false;
    });
    _watchHistory();
  }

  @override
  void dispose() {
    _historySub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final runs = _history ?? const <SprinklerRun>[];
    final offline = _offline;
    final failed = _historyError;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Column(
            children: [
              const AppTopBar(title: 'Sprinkler Logs', showBackButton: true),
              const SizedBox(height: 12),
              Expanded(
                child: ListView(
                  children: [
                    if (!_controller.isActive)
                      const Text(
                        'Sign in with the farm account to view sprinkler logs.',
                      )
                    else ...[
                      if (offline || failed)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            failed ? Symbols.error : Symbols.wifi_off,
                          ),
                          title: Text(
                            failed
                                ? 'Could not sync sprinkler logs'
                                : 'Offline · History may be out of date',
                          ),
                          trailing: TextButton(
                            onPressed: _retry,
                            child: const Text('Retry'),
                          ),
                        ),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: InputChip(
                          avatar: const Icon(Symbols.calendar_month, size: 18),
                          label: Text(
                            _dateFilter == null
                                ? 'Filter by date'
                                : DateFormat.yMMMd().format(
                                    sprinklerFarmTime(_dateFilter!),
                                  ),
                          ),
                          onPressed: _chooseDate,
                          onDeleted: _dateFilter == null
                              ? null
                              : () => _setDate(null),
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (runs.isEmpty)
                        if (_history == null && !offline && !failed)
                          const LinearProgressIndicator()
                        else
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            child: Text(
                              offline || failed
                                  ? 'Sprinkler records are unavailable.'
                                  : _dateFilter == null
                                  ? 'No sprinkler records yet.'
                                  : 'No sprinkler records for this date.',
                            ),
                          ),
                      ...runs.map(_runTile),
                      if (_moreAvailable)
                        Center(
                          child: TextButton(
                            onPressed: () {
                              setState(() {
                                _limit += _pageSize;
                                _moreAvailable = false;
                              });
                              _watchHistory();
                            },
                            child: const Text('Load more'),
                          ),
                        ),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _runTile(SprinklerRun run) {
    final date = sprinklerFarmTime(run.startedAt ?? run.recordedAt);
    final duration = run.duration;
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: const Icon(Symbols.water_drop),
        title: Text(DateFormat.yMMMMd().format(date)),
        subtitle: Text(
          [
            _activationLabel(run.mode),
            formatSprinklerTime(run.startedAt),
            if (duration != null) formatSprinklerDuration(duration),
          ].join(' · '),
        ),
        trailing: const Icon(Symbols.chevron_right),
        onTap: () => _showRunDetails(run),
      ),
    );
  }

  Future<void> _showRunDetails(SprinklerRun run) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) {
      final theme = Theme.of(context);
      final date = sprinklerFarmTime(run.startedAt ?? run.recordedAt);
      final end = run.completedAt ?? run.observedOffAt;
      final duration = run.duration;
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        DateFormat.yMMMMd().format(date),
                        style: theme.textTheme.headlineSmall,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Symbols.close),
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              Text(
                [
                  _activationLabel(run.mode),
                  if (duration != null) formatSprinklerDuration(duration),
                ].join(' · '),
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 20),
              _RunReadings(
                label: 'Time activated (On)',
                time: _detailTime(run.startedAt, date),
                measurements: run.measurements,
                sampledAt: run.activationSampleAt,
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Divider(),
              ),
              _RunReadings(
                label: 'Time stopped (Off)',
                time: _detailTime(end, date),
                measurements: run.completionMeasurements,
                sampledAt: run.completionSampleAt,
              ),
              if (run.stopReason case final reason?) ...[
                const SizedBox(height: 12),
                Text(reason, style: theme.textTheme.bodyMedium),
              ],
            ],
          ),
        ),
      );
    },
  );
}

String _activationLabel(ActivationMode mode) => switch (mode) {
  ActivationMode.manual => 'Manual',
  ActivationMode.automatic => 'Scheduled',
  ActivationMode.unknown => 'Unknown activation',
};

String _detailTime(DateTime? time, DateTime headerDate) {
  if (time == null) return 'Unavailable';
  final farmTime = sprinklerFarmTime(time);
  final formatter = DateUtils.isSameDay(farmTime, headerDate)
      ? DateFormat('h:mm:ss a')
      : DateFormat('MMM d, h:mm:ss a');
  return formatter.format(farmTime);
}

class _RunReadings extends StatelessWidget {
  const _RunReadings({
    required this.label,
    required this.time,
    required this.measurements,
    this.sampledAt,
  });

  final String label;
  final String time;
  final SprinklerMeasurements measurements;
  final DateTime? sampledAt;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final readings = [
      ('Pig surface temperature', measurements.surface, ' °C'),
      ('Humidity', measurements.humidity, '%'),
      ('Air temperature', measurements.air, ' °C'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(label, style: theme.textTheme.titleMedium),
        ),
        Text(time, style: theme.textTheme.bodyLarge),
        if (sampledAt case final sample?)
          Text(
            'Historical sample at ${DateFormat('h:mm:ss a').format(sprinklerFarmTime(sample))}',
            style: theme.textTheme.bodySmall,
          ),
        const SizedBox(height: 8),
        for (final (name, value, unit) in readings)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Expanded(child: Text(name)),
                const SizedBox(width: 12),
                Text(formatSprinklerReading(value, unit)),
              ],
            ),
          ),
      ],
    );
  }
}
