import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:prism_app/core/widgets/app_top_bar.dart';

import '../data/sprinkler_repository.dart';
import '../domain/sprinkler_recommendation.dart';
import 'sprinkler_controller.dart';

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
    final theme = Theme.of(context);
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
                      Text(
                        'Sprinkler History',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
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
                      ...runs.map((run) => _runTile(context, run)),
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

  Widget _runTile(BuildContext context, SprinklerRun run) {
    final startedAt = run.startedAt;
    final date = sprinklerFarmTime(startedAt ?? run.recordedAt);
    final duration = run.duration;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDark ? Colors.white : Colors.black87;
    final labelColor = isDark ? Colors.white60 : Colors.black54;

    Widget detail(String label, String value) => Text.rich(
      TextSpan(
        style: TextStyle(fontSize: 13, color: labelColor),
        children: [
          TextSpan(text: '$label: '),
          TextSpan(
            text: value,
            style: TextStyle(color: textColor, fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );

    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: const Icon(Symbols.water_drop),
        title: Text(
          DateFormat.yMMMMd().format(date),
          style: TextStyle(
            color: textColor,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              detail(
                'Duration',
                duration == null ? 'Unavailable' : '${duration.inSeconds} sec',
              ),
              const SizedBox(height: 2),
              detail(
                'Time activated',
                startedAt == null ? 'Unavailable' : DateFormat.jm().format(date),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
