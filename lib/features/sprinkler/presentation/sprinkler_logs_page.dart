import 'dart:async';
import 'dart:convert';

import 'package:flutter_file_dialog/flutter_file_dialog.dart';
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
  ActivationMode? _modeFilter;
  List<SprinklerRun> _todayRuns = const [];
  bool _todayLoaded = false;
  SprinklerRun? _latestRun;
  StreamSubscription<SprinklerRead<List<SprinklerRun>>>? _todaySub;
  StreamSubscription<SprinklerRead<List<SprinklerRun>>>? _latestSub;
  DateTime? _todayStart;
  Timer? _dayTimer;

  SprinklerController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _watchHistory();
    _watchSummary();
    // Refresh "today" when the farm date changes.
    _dayTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_farmTodayStart() == _todayStart) return;
      setState(() {
        _todayRuns = const [];
        _todayLoaded = false;
      });
      _watchSummary();
    });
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
    _watchSummary();
  }

  DateTime _farmTodayStart() {
    final now = sprinklerFarmTime(DateTime.now());
    return sprinklerFarmDayStart(DateTime.utc(now.year, now.month, now.day));
  }

  void _watchSummary() {
    final start = _farmTodayStart();
    _todayStart = start;
    _todaySub?.cancel();
    _latestSub?.cancel();
    _todaySub = _controller.repository
        .watchRuns(
          from: start,
          until: start.add(const Duration(days: 1)),
          limit: null,
        )
        .listen(
          (result) {
            if (!mounted) return;
            setState(() {
              _todayRuns = result.value ?? const [];
              _todayLoaded = result.value != null;
            });
          },
          onError: (Object error) {
            debugPrint('Sprinkler today stream failed: $error');
            if (mounted) setState(() => _todayLoaded = false);
          },
        );
    _latestSub = _controller.repository
        .watchRuns(from: null, until: null, limit: 1)
        .listen(
          (result) {
            if (!mounted) return;
            final value = result.value;
            setState(() {
              _latestRun = value == null || value.isEmpty ? null : value.first;
            });
          },
          onError: (Object error) {
            debugPrint('Sprinkler latest stream failed: $error');
          },
        );
  }

  Future<void> _exportAllLogs() async {
    final messenger = ScaffoldMessenger.of(context);
    void show(String message) =>
        messenger.showSnackBar(SnackBar(content: Text(message)));

    show('Preparing export…');
    try {
      // Wait for server data so the file isn't a partial offline copy.
      final result = await _controller.repository
          .watchRuns(from: null, until: null, limit: null)
          .firstWhere((r) => !r.fromCache && r.value != null)
          .timeout(const Duration(seconds: 15));
      final runs = [...result.value!]
        ..sort((a, b) => _startOf(b).compareTo(_startOf(a)));
      if (runs.isEmpty) {
        show('No logs to export');
        return;
      }
      // The first character tells Excel the file is UTF-8.
      final bytes = utf8.encode('﻿${_buildCsv(runs)}');
      final stamp = DateFormat(
        'yyyyMMdd_HHmm',
      ).format(sprinklerFarmTime(DateTime.now()));
            final saved = await FlutterFileDialog.saveFile(
        params: SaveFileDialogParams(
          data: bytes,
          fileName: 'sprinkler_logs_$stamp.csv',
        ),
      );
      if (saved != null) show('Saved ${runs.length} logs');
    } on TimeoutException {
      show('Could not reach the server. Check your internet and try again.');
    } catch (error) {
      debugPrint('Sprinkler export failed: $error');
      show('Export failed');
    }
  }

  String _buildCsv(List<SprinklerRun> runs) {
    String cell(Object? value) =>
        '"${(value ?? '').toString().replaceAll('"', '""')}"';
    String clock(DateTime? time) => time == null
        ? ''
        : DateFormat('yyyy-MM-dd HH:mm:ss').format(sprinklerFarmTime(time));

    final rows = <List<Object?>>[
      [
        'Date',
        'Mode',
        'Status',
        'Time On',
        'Time Off',
        'Duration (sec)',
        'Pig Surface Temperature On (°C)',
        'Humidity On (%)',
        'Air Temperature On (°C)',
        'Pig Surface Temperature Off (°C)',
        'Humidity Off (%)',
        'Air Temperature Off (°C)',
        'Stop Reason',
      ],
      for (final run in runs)
        [
          DateFormat('yyyy-MM-dd').format(sprinklerFarmTime(_startOf(run))),
          _activationLabel(run.mode),
          (run.completedAt ?? run.observedOffAt) == null
              ? 'Not completed'
              : 'Completed',
          clock(run.startedAt),
          clock(run.completedAt ?? run.observedOffAt),
          run.duration?.inSeconds,
          run.measurements.surface,
          run.measurements.humidity,
          run.measurements.air,
          run.completionMeasurements.surface,
          run.completionMeasurements.humidity,
          run.completionMeasurements.air,
          run.stopReason,
        ],
    ];
    return rows.map((row) => row.map(cell).join(',')).join('\r\n');
  }

  @override
  void dispose() {
    _historySub?.cancel();
    _todaySub?.cancel();
    _latestSub?.cancel();
    _dayTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final runs =
        (_history ?? const <SprinklerRun>[])
            .where((run) => _modeFilter == null || run.mode == _modeFilter)
            .toList()
          ..sort((a, b) => _startOf(b).compareTo(_startOf(a)));
    final offline = _offline;
    final failed = _historyError;
    final total = _todayRuns.fold(
      Duration.zero,
      (sum, run) => sum + (run.duration ?? Duration.zero),
    );
    final last = _latestRun?.startedAt;
    var lastText = '—';
    if (last != null) {
      final time = sprinklerFarmTime(last);
      final isToday = DateUtils.isSameDay(
        time,
        sprinklerFarmTime(DateTime.now()),
      );
      lastText = (isToday ? DateFormat.jm() : DateFormat.MMMd()).format(time);
    }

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
                        'Sign in with the farm account to view sprinkler history.',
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
                                ? 'Could not sync sprinkler history'
                                : 'Offline · History may be out of date',
                          ),
                          trailing: TextButton(
                            onPressed: _retry,
                            child: const Text('Retry'),
                          ),
                        ),
                      Row(
                        children: [
                          _statCard(
                            Symbols.water_drop,
                            "Today's Runs",
                            !_todayLoaded
                                ? '—'
                                : _todayRuns.length == 1
                                ? '1 run'
                                : '${_todayRuns.length} runs',
                          ),
                          _statCard(
                            Symbols.timer,
                            'Total Duration',
                            _todayLoaded ? formatSprinklerDuration(total) : '—',
                          ),
                          _statCard(
                            Symbols.check_circle,
                            'Last Activated',
                            lastText,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          spacing: 8,
                          children: [
                            InputChip(
                              avatar: const Icon(
                                Symbols.calendar_month,
                                size: 18,
                              ),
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
                            for (final (label, mode) in const [
                              ('All', null),
                              ('Manual', ActivationMode.manual),
                              ('Scheduled', ActivationMode.automatic),
                            ])
                              ChoiceChip(
                                label: Text(label),
                                selected: _modeFilter == mode,
                                showCheckmark: false,
                                onSelected: (_) =>
                                    setState(() => _modeFilter = mode),
                              ),
                          ],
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
                                  : _modeFilter != null
                                  ? 'No matching sprinkler records.'
                                  : _dateFilter == null
                                  ? 'No sprinkler records yet.'
                                  : 'No sprinkler records for this date.',
                            ),
                          ),
                      ..._groupedRuns(runs),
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
    final theme = Theme.of(context);
    final duration = run.duration;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _showRunDetails(run),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              const CircleAvatar(child: Icon(Symbols.water_drop)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.teal.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            _activationLabel(run.mode),
                            style: theme.textTheme.labelSmall,
                          ),
                        ),
                        Text(
                          run.startedAt == null
                              ? 'Unavailable'
                              : DateFormat.jm().format(
                                  sprinklerFarmTime(run.startedAt!),
                                ),
                          style: theme.textTheme.titleMedium,
                        ),
                        if (duration != null)
                          Text(
                            'Duration: ${formatSprinklerDuration(duration)}',
                            style: theme.textTheme.bodySmall,
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _readingSummary(run.measurements),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const Icon(Symbols.chevron_right),
            ],
          ),
        ),
      ),
    );
  }

  DateTime _startOf(SprinklerRun run) => run.startedAt ?? run.recordedAt;

  String _readingSummary(SprinklerMeasurements m) =>
      'Pig: ${formatSprinklerReading(m.surface, ' °C')} · '
      'Humidity: ${formatSprinklerReading(m.humidity, '%')} · '
      'Air: ${formatSprinklerReading(m.air, ' °C')}';

  Widget _statCard(IconData icon, String label, String value) => Expanded(
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          children: [
            Icon(icon, size: 20),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label, style: Theme.of(context).textTheme.bodySmall),
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(value, style: Theme.of(context).textTheme.titleMedium),
            ),
          ],
        ),
      ),
    ),
  );

  List<Widget> _groupedRuns(List<SprinklerRun> runs) {
    final now = sprinklerFarmTime(DateTime.now());
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    final groups = <DateTime, List<SprinklerRun>>{};
    for (final run in runs) {
      final d = sprinklerFarmTime(_startOf(run));
      groups.putIfAbsent(DateTime(d.year, d.month, d.day), () => []).add(run);
    }
    return [
      for (final MapEntry(key: day, value: items) in groups.entries) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${day == today
                      ? 'Today · '
                      : day == yesterday
                      ? 'Yesterday · '
                      : ''}${DateFormat.yMMMMd().format(day)}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              // The oldest group may be cut off by paging, so hide its count.
              if (!(_moreAvailable && day == groups.keys.last))
                Text(items.length == 1 ? '1 run' : '${items.length} runs'),
            ],
          ),
        ),
        ...items.map(_runTile),
      ],
    ];
  }

  Future<void> _showRunDetails(SprinklerRun run) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) {
      final theme = Theme.of(context);
      final date = sprinklerFarmTime(_startOf(run));
      final end = run.completedAt ?? run.observedOffAt;
      final duration = run.duration;
      final status = end == null ? 'Not completed' : 'Completed';
      final command = switch (run.mode) {
        ActivationMode.manual => 'Manual trigger via App',
        ActivationMode.automatic => 'Scheduled trigger',
        ActivationMode.unknown => 'Unknown',
      };
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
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
                  IconButton.filledTonal(
                    icon: const Icon(Symbols.close),
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                children: [
                  Chip(label: Text(_activationLabel(run.mode))),
                  if (duration != null)
                    Chip(
                      avatar: const Icon(Symbols.timer, size: 18),
                      label: Text(formatSprinklerDuration(duration)),
                    ),
                ],
              ),
              Text(status),
              const SizedBox(height: 16),
              _RunReadings(
                label: 'Time activated (On)',
                time: _detailTime(run.startedAt, date),
                measurements: run.measurements,
                sampledAt: run.activationSampleAt,
                icon: Symbols.play_circle,
                color: Colors.green,
              ),
              _RunReadings(
                label: 'Time stopped (Off)',
                time: _detailTime(end, date),
                measurements: run.completionMeasurements,
                sampledAt: run.completionSampleAt,
                icon: Symbols.stop_circle,
                color: Colors.red,
                note: run.stopReason,
              ),
              Row(
                children: [
                  Expanded(child: Text('Command: $command')),
                  OutlinedButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      _exportAllLogs();
                    },
                    child: const Text('Export All Logs'),
                  ),
                ],
              ),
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
    required this.icon,
    required this.color,
    this.sampledAt,
    this.note,
  });

  final String label;
  final String time;
  final SprinklerMeasurements measurements;
  final IconData icon;
  final Color color;
  final DateTime? sampledAt;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final readings = [
      (Symbols.savings, 'Pig surface temperature', measurements.surface, ' °C'),
      (Symbols.water_drop, 'Humidity', measurements.humidity, '%'),
      (Symbols.thermostat, 'Air temperature', measurements.air, ' °C'),
    ];
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            children: [
              const SizedBox(height: 12),
              CircleAvatar(
                radius: 16,
                backgroundColor: color.withValues(alpha: 0.15),
                child: Icon(icon, size: 20, color: color),
              ),
              Expanded(
                child: Container(
                  width: 2,
                  color: theme.colorScheme.outlineVariant,
                ),
              ),
            ],
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Card.outlined(
              margin: const EdgeInsets.only(bottom: 12),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            header: true,
                            child: Text(
                              label,
                              style: theme.textTheme.titleSmall,
                            ),
                          ),
                        ),
                        Text(
                          time,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ],
                    ),
                    if (sampledAt case final sample?)
                      Text(
                        'Historical sample at ${DateFormat('h:mm:ss a').format(sprinklerFarmTime(sample))}',
                        style: theme.textTheme.bodySmall,
                      ),
                    const Divider(),
                    for (final (readingIcon, name, value, unit) in readings)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          children: [
                            Icon(readingIcon, size: 18),
                            const SizedBox(width: 8),
                            Expanded(child: Text(name)),
                            Text(
                              formatSprinklerReading(value, unit),
                              style: theme.textTheme.titleSmall,
                            ),
                          ],
                        ),
                      ),
                    if (note case final text?)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(top: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(text),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}