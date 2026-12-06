import 'dart:async';

import 'package:flutter/material.dart';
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
  late DateTime _today;
  DateTime? _dateFilter;
  ActivationMode? _mode;
  int _limit = _pageSize;
  bool _moreAvailable = false;
  bool _offline = false;
  bool _summaryOffline = false;
  bool _historyError = false;
  bool _summaryError = false;
  List<SprinklerRun>? _history;
  List<SprinklerRun>? _todayRuns;
  StreamSubscription<SprinklerRead<List<SprinklerRun>>>? _historySub;
  StreamSubscription<SprinklerRead<List<SprinklerRun>>>? _todaySub;
  int _historyVersion = 0;
  int _todayVersion = 0;

  SprinklerController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _today = sprinklerFarmDayStart(DateTime.now());
    _controller.addListener(_onCycleUpdate);
    _watchHistory();
    _watchToday();
  }

  void _onCycleUpdate() {
    if (!mounted) return;
    final day = sprinklerFarmDayStart(DateTime.now());
    if (day != _today) {
      _today = day;
      _todayRuns = null;
      _watchToday();
    }
    setState(() {});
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

  void _watchToday() {
    final version = ++_todayVersion;
    _todaySub?.cancel();
    // Include runs that began yesterday and continued past farm midnight.
    _todaySub = _controller.repository
        .watchRuns(
          from: _today.subtract(const Duration(days: 1)),
          until: _today.add(const Duration(days: 1)),
        )
        .listen(
          (result) {
            if (!mounted || version != _todayVersion) return;
            setState(() {
              _todayRuns = result.value;
              _summaryOffline = result.fromCache;
              _summaryError = false;
            });
          },
          onError: (Object error) {
            if (!mounted || version != _todayVersion) return;
            debugPrint('Sprinkler summary stream failed: $error');
            setState(() {
              _summaryError = true;
              _todayRuns = null;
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
      _summaryError = false;
      _offline = false;
      _summaryOffline = false;
    });
    _controller.retry();
    _watchHistory();
    _watchToday();
  }

  @override
  void dispose() {
    _historySub?.cancel();
    _todaySub?.cancel();
    _controller.removeListener(_onCycleUpdate);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = _controller.activeRun;
    final now = DateTime.now().toUtc();
    final today = _todayRuns;
    final summaryRuns = [
      ...?today,
      if (active != null && today?.any((item) => item.id == active.id) != true)
        active,
    ];
    final totals = sprinklerDailyTotals(summaryRuns, _today, now);
    final advice = _controller.advice;
    final rangeEnd = _dateFilter?.add(const Duration(days: 1));
    final recentRuns = _history;
    final filtered = [
      if (active != null &&
          recentRuns?.any((record) => record.id == active.id) != true &&
          (_mode == null || _mode == active.mode) &&
          (_dateFilter == null ||
              (!active.recordedAt.isBefore(_dateFilter!) &&
                  active.recordedAt.isBefore(rangeEnd!))))
        active,
      ...?recentRuns?.where((record) => _mode == null || record.mode == _mode),
    ];
    final offline = _offline || _summaryOffline || _controller.cycleOffline;
    final failed = _historyError || _summaryError || _controller.cycleError;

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
                      Row(
                        children: [
                          Expanded(
                            child: _summary(
                              advice?.lastStopObserved == true ? 'Last observed stop' : 'Last sprinkling',
                              formatSprinklerTime(
                                advice?.lastCompletion,
                                date: true,
                              ),
                            ),
                          ),
                          Expanded(
                            child: _summary(
                              'Next reassessment',
                              formatSprinklerTime(
                                advice?.reassessAt,
                                date: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: _summary(
                              'Runs detected today',
                              today == null ? '—' : '${totals.count}',
                            ),
                          ),
                          Expanded(
                            child: _summary(
                              'Operating time today',
                              today == null
                                  ? '—'
                                  : '${formatSprinklerDuration(totals.duration)}${totals.durationIncomplete ? ' known' : ''}',
                            ),
                          ),
                        ],
                      ),
                      if (advice?.legacyTelemetry == true || advice?.lastStopObserved == true)
                        const Text('Periodic readings may miss short runs and runs during outages.'),
                      const SizedBox(height: 16),
                      Text(
                        'Sprinkler History',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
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
                          PopupMenuButton<ActivationMode>(
                            initialValue: _mode ?? ActivationMode.unknown,
                            onSelected: (value) {
                              setState(
                                () => _mode = value == ActivationMode.unknown
                                    ? null
                                    : value,
                              );
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: ActivationMode.unknown,
                                child: Text('All modes'),
                              ),
                              PopupMenuItem(
                                value: ActivationMode.manual,
                                child: Text('Manual'),
                              ),
                              PopupMenuItem(
                                value: ActivationMode.automatic,
                                child: Text('Automatic'),
                              ),
                            ],
                            child: Chip(
                              avatar: const Icon(Symbols.filter_list, size: 18),
                              label: Text(
                                _mode == null
                                    ? 'All modes'
                                    : _modeLabel(_mode!),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (filtered.isEmpty)
                        if (recentRuns == null && !offline && !failed)
                          const LinearProgressIndicator()
                        else
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            child: Text(
                              offline || failed
                                  ? 'Sprinkler records are unavailable.'
                                  : 'No sprinkler records match these filters.',
                            ),
                          ),
                      ...filtered.map(_runTile),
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

  Widget _summary(String label, String value) => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 4),
          Text(value, style: Theme.of(context).textTheme.titleSmall),
        ],
      ),
    ),
  );

  Widget _runTile(SprinklerRun run) => Card(
    child: ListTile(
      leading: const Icon(Symbols.water_drop),
      title: Text(
        '${DateFormat.yMMMd().format(sprinklerFarmTime(run.recordedAt))}'
        ' · ${_modeLabel(run.mode)}',
      ),
      subtitle: Text(
        '${_statusLabel(run.status)}'
        ' · ${run.duration == null ? 'Duration unavailable' : formatSprinklerDuration(run.duration!)}'
        '\nStart ${formatSprinklerTime(run.startedAt)}'
        '  •  ${run.observedOffAt == null ? 'End' : 'OFF seen'} '
        '${formatSprinklerTime(run.completedAt ?? run.observedOffAt)}',
      ),
      isThreeLine: true,
      trailing: const Icon(Symbols.chevron_right),
      onTap: () => _showDetails(run),
    ),
  );

  void _showDetails(SprinklerRun run) {
    final measurements = run.measurements;
    final policy = _controller.policy;
    final thi = policy == null || !SprinklerController.guidanceEnabled
        ? null
        : measurements.calculateThi(policy);
    final risk = thi == null ? null : policy!.heatRisk(thi);
    final lines = [
      'Recorded · ${formatSprinklerTime(run.recordedAt, date: true)}',
      'Start · ${formatSprinklerTime(run.startedAt, date: true)}',
      if (run.observedOffAt != null)
        'OFF observed · ${formatSprinklerTime(run.observedOffAt, date: true)}'
      else
        'End · ${formatSprinklerTime(run.completedAt, date: true)}',
      'Mode · ${_modeLabel(run.mode)}',
      'Status · ${_statusLabel(run.status)}',
      if (run.duration != null)
        'Actual duration · ${formatSprinklerDuration(run.duration!)}',
      if (measurements.air != null)
        'Air temperature at start · ${formatSprinklerReading(measurements.air, '°C')}',
      if (measurements.humidity != null)
        'Humidity at start · ${formatSprinklerReading(measurements.humidity, '%')}',
      if (measurements.surface != null)
        'Pig surface temperature at start · ${formatSprinklerReading(measurements.surface, '°C')}',
      if (thi != null) 'THI at start · ${thi.toStringAsFixed(1)}',
      if (risk != null)
        'Environmental risk at start · ${sprinklerRiskLabel(risk)} (evaluation)',
      if (run.reason != null) 'Activation reason · ${run.reason}',
      if (run.stopReason != null) 'Stop reason · ${run.stopReason}',
      if (SprinklerController.guidanceEnabled && run.intervalMinutes != null)
        'Reassessment interval · ${run.intervalMinutes} min',
      if (SprinklerController.guidanceEnabled && run.reassessAt != null)
        'Next reassessment · ${formatSprinklerTime(run.reassessAt, date: true)}',
    ];
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sprinkler Run'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: lines
                .map(
                  (line) => Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(line),
                  ),
                )
                .toList(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}

String _modeLabel(ActivationMode mode) => switch (mode) {
  ActivationMode.manual => 'Manual',
  ActivationMode.automatic => 'Automatic',
  ActivationMode.unknown => 'Mode unavailable',
};

String _statusLabel(RunStatus status) => switch (status) {
  RunStatus.completed => 'Completed',
  RunStatus.interrupted => 'Interrupted',
  RunStatus.failed => 'Failed',
  RunStatus.inProgress => 'In Progress',
  RunStatus.observed => 'Observed',
  RunStatus.unknown => 'Status unavailable',
};
