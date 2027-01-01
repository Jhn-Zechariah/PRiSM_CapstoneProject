import 'dart:async';
import 'dart:convert';

import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/app_top_bar.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';

import '../data/sprinkler_repository.dart';
import '../data/sprinkler_run_history.dart';
import '../domain/sprinkler_labels.dart';
import '../domain/sprinkler_recommendation.dart';
import 'sprinkler_controller.dart';
import 'sprinkler_formatting.dart';
import 'sprinkler_run_widgets.dart';

class SprinklerLogsPage extends StatefulWidget {
  const SprinklerLogsPage({
    super.key,
    this.controller,
    this.repository,
    this.duringRunLoader,
    this.clock,
  }) : assert(
         controller != null || repository != null,
         'SprinklerLogsPage requires a controller or repository.',
       );

  final SprinklerController? controller;
  final SprinklerLogsRepository? repository;
  final SprinklerRunHistoryLoader? duringRunLoader;
  final DateTime Function()? clock;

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

  SprinklerLogsRepository get _repository =>
      widget.repository ?? widget.controller!.repository;

  bool get _isActive =>
      widget.repository != null || (widget.controller?.isActive ?? false);

  DateTime _now() => (widget.clock ?? DateTime.now)();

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
    final mode = _modeFilter;
    _historySub = _repository
        .watchRuns(
          from: date,
          until: date?.add(const Duration(days: 1)),
          limit: date == null ? _limit : null,
          mode: mode,
        )
        .listen(
          (result) {
            if (!mounted || version != _historyVersion) return;
            setState(() {
              _offline = result.fromCache;
              _historyError = false;
              _history = result.value;
                            _moreAvailable =
                  date == null &&
                  (result.hasMore ?? (result.value?.length ?? 0) >= _limit);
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
    final farmToday = sprinklerFarmTime(_now());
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

  void _setMode(ActivationMode? mode) {
    if (_modeFilter == mode) return;
    setState(() {
      _modeFilter = mode;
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
    final now = sprinklerFarmTime(_now());
    return sprinklerFarmDayStart(DateTime.utc(now.year, now.month, now.day));
  }

  void _watchSummary() {
    final start = _farmTodayStart();
    _todayStart = start;
    _todaySub?.cancel();
    _latestSub?.cancel();
    _todaySub = _repository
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
    _latestSub = _repository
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
      final result = await _repository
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
            final bytes = utf8.encode('\uFEFF${_buildCsv(runs)}');
      final stamp = DateFormat(
        'yyyyMMdd_HHmm',
      ).format(sprinklerFarmTime(_now()));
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
          sprinklerModeLabel(run.mode),
          sprinklerStatusLabel(run.status),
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
    final c = context.prism;
    final runs = [...?_history]
      ..sort((a, b) => _startOf(b).compareTo(_startOf(a)));
    final offline = _offline;
    final failed = _historyError;
       final today = sprinklerDailyTotals(_todayRuns, _todayStart!, _now());
    final last = _latestRun?.startedAt;
    var lastText = '—';
    if (last != null) {
      final time = sprinklerFarmTime(last);
      final isToday = DateUtils.isSameDay(time, sprinklerFarmTime(_now()));
      lastText = (isToday ? DateFormat.jm() : DateFormat.MMMd()).format(time);
    }

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            PrismSpacing.lg,
            PrismSpacing.lg,
            PrismSpacing.lg,
            0,
          ),
          child: Column(
            children: [
              AppTopBar(
                title: 'Sprinkler Logs',
                showBackButton: true,
                actions: [
                  if (_isActive)
                    IconButton(
                      tooltip: 'Export logs as CSV',
                      icon: const Icon(Icons.download_outlined),
                      onPressed: _exportAllLogs,
                    ),
                ],
              ),
              const SizedBox(height: PrismSpacing.md),
              Expanded(
                child: ListView(
                  children: [
                    if (!_isActive)
                      Text(
                        'Sign in with the farm account to view sprinkler history.',
                        style: PrismText.body.copyWith(color: c.textSecondary),
                      )
                    else ...[
                      if (offline || failed)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            failed ? Symbols.error : Symbols.wifi_off,
                            color: failed ? c.danger : c.warning,
                          ),
                          title: Text(
                            failed
                                ? 'Could not sync sprinkler history'
                                : 'Offline · History may be out of date',
                            style: PrismText.body.copyWith(
                              color: c.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          trailing: TextButton(
                            onPressed: _retry,
                            child: const Text('Retry'),
                          ),
                        ),
                      Row(
                        spacing: PrismSpacing.sm,
                        children: [
                          _statCard(
                            Symbols.water_drop,
                            "Today's Runs",
                                                        !_todayLoaded
                                ? '—'
                                : today.count == 1
                                ? '1 run'
                                : '${today.count} runs',
                          ),
                          _statCard(
                            Symbols.timer,
                            "Today's Duration",
                                                        _todayLoaded
                                ? '${formatSprinklerDuration(today.duration)}'
                                      '${today.durationIncomplete ? '+' : ''}'
                                : '—',
                          ),
                          _statCard(
                            Symbols.check_circle,
                            'Last Activated',
                            lastText,
                          ),
                        ],
                      ),
                      const SizedBox(height: PrismSpacing.sm),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          spacing: PrismSpacing.sm,
                          children: [
                            InputChip(
                              avatar: Icon(
                                Symbols.calendar_month,
                                size: 18,
                                color: c.water,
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
                              deleteIconColor: c.textMuted,
                              backgroundColor: c.surface,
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
                                selectedColor: c.infoContainer,
                                backgroundColor: c.surface,
                                labelStyle: PrismText.label.copyWith(
                                  color: _modeFilter == mode
                                      ? c.info
                                      : c.textSecondary,
                                ),
                                onSelected: (_) => _setMode(mode),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: PrismSpacing.sm),
                      if (runs.isEmpty)
                        if (_history == null && !offline && !failed)
                          const _SprinklerLogsSkeleton()
                        else
                          _emptyState(
                            icon: failed || offline
                                ? Symbols.wifi_off
                                : Symbols.water_drop,
                            title: failed || offline
                                ? 'Sprinkler records unavailable'
                                : _modeFilter != null
                                ? 'No matching sprinkler runs'
                                : _dateFilter != null
                                ? 'No sprinkler runs on this date'
                                : 'No sprinkler runs recorded yet',
                            message: failed || offline
                                ? 'Check your connection and tap Retry to load sprinkler history.'
                                : _modeFilter != null
                                ? 'Try a different activation mode or clear the date filter.'
                                : _dateFilter != null
                                ? 'Choose another date or clear the date filter.'
                                : 'Sprinkler runs will appear here after the sprinkler turns on, whether manually or by schedule.',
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
                      const SizedBox(height: PrismSpacing.md),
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

  Widget _emptyState({
    required IconData icon,
    required String title,
    required String message,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: PrismSpacing.lg),
    child: PrismEmptyState(icon: icon, title: title, message: message),
  );

  Future<void> _showRunDetails(SprinklerRun run) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: context.prism.surface,
    builder: (context) => SprinklerRunDetailsSheet(
      run: run,
      historyLoader: widget.duringRunLoader,
      clock: widget.clock,
    ),
  );

  DateTime _startOf(SprinklerRun run) => run.startedAt ?? run.recordedAt;

  Widget _statCard(IconData icon, String label, String value) {
    final c = context.prism;
    return Expanded(
      child: PrismCard(
        padding: const EdgeInsets.all(PrismSpacing.sm),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: c.water),
            const SizedBox(height: PrismSpacing.xs),
            SizedBox(
              height: 32,
              child: Center(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PrismText.caption.copyWith(color: c.textSecondary),
                ),
              ),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                style: PrismText.label.copyWith(
                  fontSize: 14,
                  color: c.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _groupedRuns(List<SprinklerRun> runs) {
    final now = sprinklerFarmTime(_now());
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    final groups = <DateTime, List<SprinklerRun>>{};
    for (final run in runs) {
      final d = sprinklerFarmTime(_startOf(run));
      groups.putIfAbsent(DateTime(d.year, d.month, d.day), () => []).add(run);
    }
    final c = context.prism;
    final latestNow = _now();
    return [
      for (final MapEntry(key: day, value: items) in groups.entries) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, PrismSpacing.md, 4, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${day == today
                      ? 'Today · '
                      : day == yesterday
                      ? 'Yesterday · '
                      : ''}${DateFormat.yMMMMd().format(day)}',
                  style: PrismText.label.copyWith(
                    fontSize: 14,
                    color: c.textPrimary,
                  ),
                ),
              ),
              // The oldest group may be cut off by paging, so hide its count.
              if (!(_moreAvailable && day == groups.keys.last))
                Text(
                  items.length == 1 ? '1 run' : '${items.length} runs',
                  style: PrismText.caption.copyWith(color: c.textMuted),
                ),
            ],
          ),
        ),
        for (final run in items)
          SprinklerRunCard(
            run: run,
            now: latestNow,
            onTap: () => _showRunDetails(run),
          ),
      ],
    ];
  }
}

class _SprinklerLogsSkeleton extends StatelessWidget {
  const _SprinklerLogsSkeleton();

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(6),
      ),
    );
    return Semantics(
      label: 'Loading sprinkler logs',
      child: ExcludeSemantics(
        child: Column(
          key: const ValueKey('sprinkler-logs-loading'),
          children: [
            for (var i = 0; i < 3; i++)
              PrismCard(
                margin: const EdgeInsets.only(bottom: PrismSpacing.sm),
                padding: const EdgeInsets.all(PrismSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        bar(72, 20),
                        const SizedBox(width: PrismSpacing.sm),
                        bar(88, 20),
                      ],
                    ),
                    const SizedBox(height: PrismSpacing.md),
                    bar(170, 15),
                    const SizedBox(height: PrismSpacing.sm),
                    bar(120, 12),
                    const SizedBox(height: PrismSpacing.md),
                    bar(130, 12),
                    const SizedBox(height: 6),
                    bar(96, 15),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
