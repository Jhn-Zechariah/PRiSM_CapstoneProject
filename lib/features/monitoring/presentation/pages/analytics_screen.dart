import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/services/account_cache_policy.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';
import 'package:prism_app/features/dashboard/presentation/pages/Dashboard_Screen.dart';
import 'package:prism_app/features/monitoring/data/monitoring_history_store.dart';
import 'package:prism_app/features/monitoring/data/monitoring_report_service.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_error_text.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_thresholds.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_time.dart';
import 'package:prism_app/features/monitoring/presentation/widgets/custom_range_sheet.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_labels.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_controller.dart';
import 'package:prism_app/core/widgets/app_top_bar.dart';

const _pump = Color(0xFF0F766E);

// Same three readings as Sprinkler Logs: name, icon, color, unit.
const _readingRows = <(String, IconData, Color, String)>[
  ('Pig surface temperature', Icons.thermostat, Color(0xFFC2410C), '°C'),
  ('Air humidity', Icons.water_drop, Color(0xFF1D6FB8), '%'),
  ('Air temperature', Icons.air, Color(0xFFA16207), '°C'),
];

// ── Sensors ──────────────────────────────────────────────────────────────────

class _Sensor {
  final String name, unit, liveKey, validKey;
  // Field names in the hourly summary documents.
  final String minKey, maxKey, sumKey, countKey;
  final Color color;
  final double prefLow, prefHigh, axisLow, axisHigh;
  // Accepted raw values.
  final double validLow, validHigh;

  const _Sensor({
    required this.name,
    required this.unit,
    required this.liveKey,
    required this.validKey,
    required this.minKey,
    required this.maxKey,
    required this.sumKey,
    required this.countKey,
    required this.color,
    required this.prefLow,
    required this.prefHigh,
    required this.axisLow,
    required this.axisHigh,
    required this.validLow,
    required this.validHigh,
  });

  double? read(Map? data) {
    if (data == null || data[validKey] == false) return null;
    final raw = data[liveKey];
    if (raw is! num) return null;
    final v = raw.toDouble();
    if (!v.isFinite || v < validLow || v > validHigh) return null;
    return v;
  }

  String format(double v) =>
      unit == '%' ? '${v.toStringAsFixed(1)}%' : '${v.toStringAsFixed(1)}$unit';
  String get pref =>
      'Preferred ${monitoringPreferredRangeText(prefLow, prefHigh, unit)}';
}

const _temperature = _Sensor(
  name: 'Pig surface temperature',
  unit: '°C',
  liveKey: 'pigBodyTemp',
  validKey: 'pigBodyTempValid',
  minKey: 'min',
  maxKey: 'max',
  sumKey: 'sum',
  countKey: 'count',
  color: Color(0xFFC2410C),
  prefLow: MonitoringThresholds.pigTempLow,
  prefHigh: MonitoringThresholds.pigTempHigh,
  axisLow: 30,
  axisHigh: 40,
  validLow: 0,
  validHigh: 80,
);

const _humidity = _Sensor(
  name: 'Air humidity',
  unit: '%',
  liveKey: 'ambientHumidity',
  validKey: 'ambientHumidityValid',
  minKey: 'humMin',
  maxKey: 'humMax',
  sumKey: 'humSum',
  countKey: 'humCount',
  color: Color(0xFF1D6FB8),
  prefLow: MonitoringThresholds.humidityLow,
  prefHigh: MonitoringThresholds.humidityHigh,
  axisLow: 50,
  axisHigh: 100,
  validLow: 1,
  validHigh: 100,
);

const _ambient = _Sensor(
  name: 'Air temperature',
  unit: '°C',
  liveKey: 'ambientTemp',
  validKey: 'ambientTempValid',
  minKey: 'tempMin',
  maxKey: 'tempMax',
  sumKey: 'tempSum',
  countKey: 'tempCount',
  color: Color(0xFFA16207),
  prefLow: MonitoringThresholds.airTempLow,
  prefHigh: MonitoringThresholds.airTempHigh,
  axisLow: 10,
  axisHigh: 40,
  validLow: -39,
  validHigh: 79,
);

const _sensors = [_temperature, _humidity, _ambient];

// ── Data ─────────────────────────────────────────────────────────────────────

class _Stats {
  double sum = 0;
  int count = 0;
  double? min, max;
  double firstSum = 0, secondSum = 0;
  int firstCount = 0, secondCount = 0;

  void add(
    double lo,
    double hi,
    double total,
    int n, {
    bool? firstHalf,
  }) {
    if (n <= 0 || !lo.isFinite || !hi.isFinite || !total.isFinite || hi < lo) {
      return;
    }
    sum += total;
    count += n;
    min = min == null ? lo : math.min(min!, lo);
    max = max == null ? hi : math.max(max!, hi);
    if (firstHalf == true) {
      firstSum += total;
      firstCount += n;
    } else if (firstHalf == false) {
      secondSum += total;
      secondCount += n;
    }
  }

  double? get avg => count == 0 ? null : sum / count;
  double? get firstAvg => firstCount == 0 ? null : firstSum / firstCount;
  double? get secondAvg => secondCount == 0 ? null : secondSum / secondCount;
}

/// One plotted bucket average, anchored at the bucket's Philippine Time start.
class _Point {
  final DateTime time;
  final double value;
  const _Point(this.time, this.value);
}

/// Pig surface temperature, humidity and air temperature saved by the
/// Sprinkler Logs.
class _Reading {
  final double? surface, humidity, air;
  final DateTime? sampledAt;
  const _Reading({this.surface, this.humidity, this.air, this.sampledAt});
  static const none = _Reading();

  double? at(int i) => switch (i) {
    0 => surface,
    1 => humidity,
    _ => air,
  };
}

/// Recorded sprinkler run with its saved ON/OFF readings. Wraps the shared
/// [SprinklerRun] model so Analytics uses the same statuses, modes and
/// duration rules as Reports without inventing missing timestamps.
class _Run {
  _Run(this.source, {this.atOn = _Reading.none, this.atOff = _Reading.none});

  final SprinklerRun source;
  final _Reading atOn, atOff;

  DateTime? get startedAt => source.startedAt;
  DateTime get recordedAt => source.recordedAt;
  DateTime get displayStart => source.startedAt ?? source.recordedAt;
  bool get ongoing => source.status == RunStatus.inProgress;
  ActivationMode get mode => source.mode;
  RunStatus get status => source.status;
  String? get stopReason => source.stopReason;

  /// Confirmed end of the run, or null when it is still running or was never
  /// recorded. Never invents an OFF time.
  DateTime? get end {
    if (ongoing) return null;
    if (source.status == RunStatus.observed) return source.observedOffAt;
    final start = source.startedAt;
    return source.completedAt ??
        (start != null && source.duration != null
            ? start.add(source.duration!)
            : null);
  }

  Duration? appliedDuration(DateTime now) =>
      sprinklerAppliedRunDuration(source, now: now);

  /// Interval to shade on the chart. Only runs that actually applied water
  /// with a confirmed start are shaded; a running pump is shaded up to [now].
  (DateTime, DateTime)? shadeInterval(DateTime now) {
    if (!source.appliedWater) return null;
    final start = source.startedAt;
    if (start == null) return null;
    final DateTime? finish;
    if (ongoing) {
      finish = now.isAfter(start) ? now : start;
    } else {
      finish =
          source.completedAt ??
          (source.duration != null ? start.add(source.duration!) : null);
    }
    if (finish == null || finish.isBefore(start)) return null;
    return (start, finish);
  }
}

class _CacheEntry {
  final String key;
  final Future<_Data> future;
  _CacheEntry(this.key, this.future);
}

class _Data {
  DateTime from = DateTime.now(), to = DateTime.now(), now = DateTime.now();
  Duration bucket = const Duration(hours: 1);
  final series = <_Sensor, List<_Point>>{for (final s in _sensors) s: []};
  final stats = <_Sensor, _Stats>{for (final s in _sensors) s: _Stats()};
  List<_Run> runs = [];
  int missingHours = 0;
  bool sprinklerAvailable = false;
  String? sprinklerError;
  SprinklerReportSummary? sprinklerSummary;
}

/// Synthetic plotted periods for [AnalyticsScreen.preloadedData], used only by
/// widget tests to render Analytics without Firebase or sensor hardware.
@visibleForTesting
class AnalyticsSampleData {
  const AnalyticsSampleData({
    required this.from,
    required this.to,
    this.bucket = const Duration(hours: 1),
    required this.samples,
  });

  final DateTime from;
  final DateTime to;
  final Duration bucket;
  final List<AnalyticsSample> samples;
}

/// One plotted period of sensor averages for [AnalyticsSampleData].
@visibleForTesting
class AnalyticsSample {
  const AnalyticsSample({
    required this.time,
    this.pigTemp,
    this.humidity,
    this.airTemp,
  });

  final DateTime time;
  final double? pigTemp;
  final double? humidity;
  final double? airTemp;
}

_Data _dataFromSamples(AnalyticsSampleData source) {
  final data = _Data()
    ..from = source.from
    ..to = source.to
    ..now = source.to
    ..bucket = source.bucket;
  final midpoint = source.from.add(
    Duration(
      microseconds: source.to.difference(source.from).inMicroseconds ~/ 2,
    ),
  );
  final ordered = [...source.samples]..sort((a, b) => a.time.compareTo(b.time));
  void addValue(_Sensor sensor, DateTime time, double? value) {
    if (value == null || !value.isFinite) return;
    final bucketStart = monitoringBucketStart(time, source.bucket);
    data.series[sensor]!.add(_Point(bucketStart, value));
    data.stats[sensor]!.add(
      value,
      value,
      value,
      1,
      firstHalf: time.isBefore(midpoint),
    );
  }

  for (final sample in ordered) {
    addValue(_temperature, sample.time, sample.pigTemp);
    addValue(_humidity, sample.time, sample.humidity);
    addValue(_ambient, sample.time, sample.airTemp);
  }
  return data;
}

/// Records water pump runs so Analytics can shade them on the charts.
class PumpRunLog {
  static final _col = FirebaseFirestore.instance.collection('sprinkler_runs');

  static Future<void> start() async {
    try {
      await _col.add({'startAt': Timestamp.now(), 'endAt': null});
    } catch (e) {
      debugPrint('[PumpRunLog] start failed: $e');
    }
  }

  static Future<void> stop() async {
    try {
      final open = await _col.where('endAt', isNull: true).get();
      for (final doc in open.docs) {
        await doc.reference.update({'endAt': Timestamp.now()});
      }
    } catch (e) {
      debugPrint('[PumpRunLog] stop failed: $e');
    }
  }
}

const _ranges = ['Today', '7 days', '30 days', 'Custom'];

ReportRange _reportRangeFor(
  int range,
  DateTime now, {
  DateTime? customStart,
  DateTime? customEnd,
}) {
  switch (range) {
    case 0:
      return ReportRange.today(now);
    case 1:
      return ReportRange.lastDays(now, 7, preset: ReportPreset.last7Days);
    case 2:
      return ReportRange.lastDays(now, 30, preset: ReportPreset.last30Days);
    case 3:
      if (customStart != null && customEnd != null) {
        return ReportRange.customSpan(customStart, customEnd, now);
      }
      return ReportRange.today(now);
    default:
      return ReportRange.today(now);
  }
}

// Same bucket size as Reports: hourly up to 48 hours, daily after that.
Duration _bucketFor(int range, DateTime? s, DateTime? e) {
  Duration span = const Duration(hours: 1);
  if (range == 3 && s != null && e != null) {
    span = e.difference(s);
  } else if (range == 1) {
    span = const Duration(days: 7);
  } else if (range == 2) {
    span = const Duration(days: 30);
  }
  return span > const Duration(hours: 48)
      ? const Duration(days: 1)
      : const Duration(hours: 1);
}

String _bucketName(Duration b) => b.inHours >= 24
    ? 'daily'
    : (b.inHours == 1 ? 'hourly' : '${b.inHours}-hour');

Future<_Data> _loadData(
  int range,
  SprinklerController? controller, {
  DateTime? customStart,
  DateTime? customEnd,
}) async {
  final now = DateTime.now();
  final todayMidnight = monitoringFarmDayStart(now);
  final reportRange = _reportRangeFor(
    range,
    now,
    customStart: customStart,
    customEnd: customEnd,
  );
  final from = reportRange.start;
  final to = reportRange.endExclusive;
  final data = _Data()
    ..now = now
    ..to = to
    ..from = from
    ..bucket = _bucketFor(range, from, to)
    ..sprinklerAvailable = controller != null;

  final midpoint = from.add(
    Duration(microseconds: to.difference(from).inMicroseconds ~/ 2),
  );
  final sums = <_Sensor, Map<int, _Stats>>{for (final s in _sensors) s: {}};

  void add(_Sensor s, DateTime t, double lo, double hi, double total, int n) {
    data.stats[s]!.add(lo, hi, total, n, firstHalf: t.isBefore(midpoint));
    final bucketStart = monitoringBucketStart(t, data.bucket);
    sums[s]!
        .putIfAbsent(bucketStart.millisecondsSinceEpoch, _Stats.new)
        .add(lo, hi, total, n);
  }

  bool addHourlySummary(DateTime hourStart, Map<String, dynamic>? m) {
    if (m == null) return false;
    final timestamp = hourStart.add(const Duration(minutes: 30));
    var anyValid = false;
    for (final s in _sensors) {
      final lo = (m[s.minKey] as num?)?.toDouble();
      final hi = (m[s.maxKey] as num?)?.toDouble();
      final total = (m[s.sumKey] as num?)?.toDouble();
      final n = (m[s.countKey] as num?)?.toInt() ?? 0;
      if (lo == null || hi == null || total == null || n <= 0) continue;
      if (!lo.isFinite || !hi.isFinite || !total.isFinite || hi < lo) continue;
      if (lo < s.validLow || hi > s.validHigh) continue;
      anyValid = true;
      add(s, timestamp, lo, hi, total, n);
    }
    return anyValid;
  }

  Future<void> addRawReadings(DateTime start, DateTime end) async {
    if (!end.isAfter(start)) return;
    final readings = await loadRawReportReadings(start, end, now: now);
    for (final reading in readings) {
      final timestamp = reading.timestamp;
      if (timestamp.isBefore(start) || !timestamp.isBefore(end)) continue;
      for (final s in _sensors) {
        final v = s.read(reading.data);
        if (v != null) add(s, timestamp, v, v, v, 1);
      }
    }
  }

  // Past time uses the same split as Reports: hourly summarized data for
  // completed hours, recent raw readings for partial boundary hours and
  // today. Missing completed hours are reported instead of being zero-filled.
  Future<void> addPastWindow(DateTime start, DateTime end) async {
    if (!end.isAfter(start)) return;
    final firstFullHour = monitoringCeilHour(start);
    final lastFullEnd = monitoringFloorHour(end);
    if (!firstFullHour.isBefore(lastFullEnd)) {
      await addRawReadings(start, end);
      return;
    }
    if (start.isBefore(firstFullHour)) {
      await addRawReadings(start, firstFullHour);
    }
    final summaries = await MonitoringHistoryStore.hourly(
      firstFullHour,
      lastFullEnd,
    );
    final allowRawFallback = to.difference(from) < const Duration(hours: 6);
    var hour = firstFullHour;
    while (hour.isBefore(lastFullEnd)) {
      final next = hour.add(const Duration(hours: 1));
      final used = addHourlySummary(hour, summaries[hour.millisecondsSinceEpoch]);
      if (!used) {
        if (allowRawFallback) {
          final segmentEnd = next.isAfter(end) ? end : next;
          await addRawReadings(hour, segmentEnd);
        } else {
          data.missingHours++;
        }
      }
      hour = next;
    }
    if (lastFullEnd.isBefore(end)) {
      await addRawReadings(lastFullEnd, end);
    }
  }

  if (to.isAfter(from)) {
    if (!from.isBefore(todayMidnight)) {
      await addRawReadings(from, to);
    } else {
      final pastEnd = to.isBefore(todayMidnight) ? to : todayMidnight;
      if (pastEnd.isAfter(from)) await addPastWindow(from, pastEnd);
      if (to.isAfter(todayMidnight)) {
        await addRawReadings(todayMidnight, to);
      }
    }
  }

  for (final s in _sensors) {
    final keys = sums[s]!.keys.toList()..sort();
    for (final key in keys) {
      data.series[s]!.add(
        _Point(DateTime.fromMillisecondsSinceEpoch(key), sums[s]![key]!.avg!),
      );
    }
  }

  if (controller != null) {
    try {
      final result = await controller.repository
          .watchRuns(from: from, until: to, limit: null)
          .firstWhere((r) => r.value != null)
          .timeout(const Duration(seconds: 15));
      final summary = buildSprinklerReportSummary(
        result.value ?? const [],
        rangeStart: from,
        rangeEndExclusive: to,
        now: now,
        fromCache: result.fromCache,
      );
      data.sprinklerSummary = summary;
      final runs = [
        for (final r in summary.runs)
          _Run(
            r,
            atOn: _Reading(
              surface: r.measurements.surface?.toDouble(),
              humidity: r.measurements.humidity?.toDouble(),
              air: r.measurements.air?.toDouble(),
              sampledAt: r.activationSampleAt,
            ),
            atOff: _Reading(
              surface: r.completionMeasurements.surface?.toDouble(),
              humidity: r.completionMeasurements.humidity?.toDouble(),
              air: r.completionMeasurements.air?.toDouble(),
              sampledAt: r.completionSampleAt,
            ),
          ),
      ];
      runs.sort((a, b) {
        final byTime = a.displayStart.compareTo(b.displayStart);
        return byTime != 0 ? byTime : a.source.id.compareTo(b.source.id);
      });
      data.runs = runs;
    } catch (e) {
      debugPrint('[Analytics] pump runs failed: $e');
      data.sprinklerError = describeSprinklerLoadError(e);
    }
  }
  return data;
}

// ── Formatting ───────────────────────────────────────────────────────────────

String _stamp(DateTime t) => formatMonitoringShortDateTime(t);
String _hm(DateTime t) => formatMonitoringTime(t);
String _hms(DateTime t) => formatMonitoringClock(t);
DateTime _farm(DateTime t) => monitoringFarmTime(t);
String _md(DateTime t) => formatMonitoringShortDate(t);
double _flat(String unit) => monitoringFlatThreshold(unit);
String _chartAxisTime(DateTime t, Duration span) =>
    formatMonitoringAxisTime(t, span);

// With seconds, like the Sprinkler Logs (3:52:20 AM), in Philippine Time.
String _stampS(DateTime t) =>
    '${formatMonitoringShortDate(t)}, ${formatMonitoringClock(t)}';

String _bucketLabel(_Data data, DateTime bucketStart) {
  if (data.bucket.inHours >= 24) {
    return formatMonitoringBucketLabel(bucketStart, data.bucket);
  }
  final bucketEnd = bucketStart.add(data.bucket);
  final end = bucketEnd.isAfter(data.to) ? data.to : bucketEnd;
  return formatMonitoringPeriod(bucketStart, end);
}

String _formatReading(double? value, String unit) => value == null
    ? '--'
    : (unit == '%'
          ? '${value.toStringAsFixed(1)}%'
          : '${value.toStringAsFixed(1)}$unit');

String formatSprinklerDuration(Duration duration) =>
    formatMonitoringDuration(duration);

String formatSprinklerReading(double value, String unit) =>
    _formatReading(value, unit);

bool _sameFarmDay(DateTime a, DateTime b) {
  final fa = monitoringFarmTime(a);
  final fb = monitoringFarmTime(b);
  return fa.year == fb.year && fa.month == fb.month && fa.day == fb.day;
}

// ── Screen ───────────────────────────────────────────────────────────────────

class AnalyticsScreen extends StatefulWidget {
  final SprinklerController? controller;

  /// Preloaded plotted periods used by widget tests. Production screens leave
  /// this null and load real Firestore/sensor history.
  @visibleForTesting
  final AnalyticsSampleData? preloadedData;

  /// When true the screen is hosted inside the main navigation tabs, so it
  /// uses the app drawer button and the parent Scaffold instead of pushing
  /// its own route.
  final bool embedded;

  /// When false the parent screen (the Monitoring hub) already provides the
  /// top bar with the drawer button.
  final bool showTopBar;

  const AnalyticsScreen({
    super.key,
    this.controller,
    this.preloadedData,
    this.embedded = false,
    this.showTopBar = true,
  });

  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> {
  int _range = 0;
  int _tab = 0;
  DateTime? _customStart;
  DateTime? _customEnd;
  // Static: survives leaving and reopening this page, so no new reads.
  static final _cache = <int, _CacheEntry>{};
  static String? _cacheOwner;

  @override
  void didUpdateWidget(covariant AnalyticsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      // Sprinkler runs become available after the farm claim is verified;
      // drop cached data so the charts can include them.
      _cache.remove(_range);
      _local.remove(_range);
    }
  }

  // Today reloads every 15 minutes, Week and Month once per hour.
  String _keyFor(int range) {
    if (range == 3) {
      return '3-${_customStart?.millisecondsSinceEpoch}-${_customEnd?.millisecondsSinceEpoch}';
    }
    final n = monitoringFarmTime(DateTime.now());
    final slot = range == 0 ? n.minute ~/ 15 : 0;
    return '$range-${n.year}-${n.month}-${n.day}-${n.hour}-$slot';
  }

  // Used only when the session cache is not allowed, so rebuilds don't reload.
  final _local = <int, Future<_Data>>{};

  Future<_Data> _load(int range, {bool force = false}) {
    final preloaded = widget.preloadedData;
    if (preloaded != null) {
      return Future.value(_dataFromSamples(preloaded));
    }
    if (force) _local.remove(range);
    if (!AccountCachePolicy.canUseCache && _local[range] != null) {
      return _local[range]!;
    }
    final uid = AccountCachePolicy.currentUid;
    if (_cacheOwner != uid || !AccountCachePolicy.canUseCache) {
      _cache.clear();
      _cacheOwner = uid;
    }
    final key = _keyFor(range);
    final hit = _cache[range];
    if (!force &&
        AccountCachePolicy.canUseCache &&
        hit != null &&
        hit.key == key) {
      return hit.future;
    }
    final future = _loadData(
      range,
      widget.controller,
      customStart: _customStart,
      customEnd: _customEnd,
    );
    _cache[range] = _CacheEntry(key, future);
    if (!AccountCachePolicy.canUseCache) _local[range] = future;
    // A failed load must not stay cached, or Retry would do nothing.
    future.then(
      (_) {},
      onError: (_) {
        if (_cache[range]?.future == future) _cache.remove(range);
      },
    );
    return future;
  }

  Future<_Data> get _future => _load(_range);

  Future<void> _refresh() async {
    final f = _load(_range, force: true);
    setState(() {});
    try {
      await f;
    } catch (_) {} // the FutureBuilder shows the error
  }

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;
  Color get _text => context.prism.textPrimary;
  Color get _muted => context.prism.textSecondary;
  Color get _surface => context.prism.surface;

  String get _rangeText => const [
    'today',
    'the last 7 days',
    'the last 30 days',
    'the custom range',
  ][_range];

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final content = SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: PrismSpacing.maxContentWidth,
          ),
          child: RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: PrismSpacing.pagePadding,
              children: [
                if (widget.showTopBar) ...[
                  _header(),
                  const SizedBox(height: 20),
                ] else
                  const SizedBox(height: 4),
                _rangeSelector(),
                if (_range == 3 &&
                    _customStart != null &&
                    _customEnd != null) ...[
                  const SizedBox(height: 10),
                  _customBanner(),
                ],
                const SizedBox(height: 14),
                _tabSelector(),
                const SizedBox(height: 16),
                FutureBuilder<_Data>(
                  key: ValueKey(
                    '$_range-${_customStart?.millisecondsSinceEpoch}-${_customEnd?.millisecondsSinceEpoch}',
                  ),
                  future: _future,
                  builder: (context, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return _loadingSkeleton();
                    }
                    if (snap.hasError) {
                      debugPrint('[Analytics] load failed: ${snap.error}');
                      final message = describeMonitoringLoadError(
                        snap.error!,
                        fallback:
                            'The data could not be read from the farm '
                            'database. Try again.',
                      );
                      return PrismCard(
                        child: PrismEmptyState(
                          icon: Icons.cloud_off,
                          title: 'Could not load data',
                          message: message,
                          actionLabel: 'Retry',
                          onAction: _refresh,
                        ),
                      );
                    }
                    return _body(snap.data!);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (widget.embedded) return content;
    return Scaffold(backgroundColor: c.pageBackground, body: content);
  }

  Widget _loadingSkeleton() {
    final c = context.prism;
    Widget bar(double width, {double height = 14}) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(8),
      ),
    );
    return Column(
      children: [
        for (var card = 0; card < 3; card++)
          PrismCard(
            margin: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                bar(140, height: 18),
                const SizedBox(height: 10),
                bar(220),
                const SizedBox(height: 20),
                Container(
                  height: card == 0 ? 160 : 110,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: c.surfaceAlt,
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _header() =>
      AppTopBar(title: 'Analytics', showBackButton: !widget.embedded);

  Widget _choice(
    String label,
    bool selected,
    VoidCallback onTap, {
    double radius = 14,
    IconData? icon,
  }) {
    final c = context.prism;
    final fg = selected ? Colors.white : c.textSecondary;
    final bg = selected ? c.brandNavy : c.surface;
    final borderColor = selected ? c.brandNavy : c.border;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            alignment: Alignment.center,
            constraints: const BoxConstraints(minHeight: 46),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 16, color: fg),
                  const SizedBox(width: 5),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 2,
                    softWrap: true,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: fg,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _rangeSelector() => PrismSegmentedTabs(
    tabs: _ranges,
    selectedIndex: _range,
    onTabSelected: _onRangeTap,
  );

  Future<void> _onRangeTap(int i) async {
    if (i == 3) {
      await _pickCustom();
    } else {
      setState(() => _range = i);
    }
  }

  Future<void> _pickCustom() async {
    final now = DateTime.now();
    final initialEnd = _customEnd ?? now;
    final initialStart =
        _customStart ?? initialEnd.subtract(const Duration(days: 6));
    final picked = await showCustomRangeSheet(
      context,
      initialStart: initialStart,
      initialEnd: initialEnd,
    );
    // Closed without applying: keep the current range.
    if (!mounted || picked == null) return;
    setState(() {
      _customStart = picked.start;
      _customEnd = picked.end;
      _range = 3;
      _cache.remove(3);
      _local.remove(3);
    });
  }

  Widget _customBanner() {
    final c = context.prism;
    final range = ReportRange.customSpan(
      _customStart!,
      _customEnd!,
      DateTime.now(),
    );
    return Material(
      color: c.infoContainer,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _pickCustom,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.info.withValues(alpha: 0.30)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.schedule, size: 18, color: c.info),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_stamp(range.start)}  →  ${_stamp(range.displayEnd)}',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    _small(
                      'Philippine Time (UTC+8) · the end time is not included',
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.edit, size: 17, color: c.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tabSelector() {
    const labels = ['Overview', 'Temperature', 'Humidity & air'];
    // Wrap instead of squeezing labels with FittedBox: on narrow screens or
    // with large font sizes a tab drops to the next row at full readable size.
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (var i = 0; i < labels.length; i++)
          _choice(labels[i], _tab == i, () => setState(() => _tab = i)),
      ],
    );
  }

  Widget _card(List<Widget> children) => PrismCard(
    margin: const EdgeInsets.only(bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );

  Text _title(String t) =>
      Text(t, style: PrismText.cardTitle.copyWith(fontSize: 17, color: _text));

  Text _small(String t, {Color? color}) =>
      Text(t, style: PrismText.bodySmall.copyWith(color: color ?? _muted));

  /// Icon badge + title + subtitle used to open every Analytics card with the
  /// same visual hierarchy as the other screens.
  Widget _cardHeading(
    IconData icon,
    Color accent,
    String title,
    String subtitle,
  ) {
    return Row(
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
              _title(title),
              const SizedBox(height: 2),
              _small(subtitle),
            ],
          ),
        ),
      ],
    );
  }

  Widget _dot(Color c) => Container(
    width: 10,
    height: 10,
    margin: const EdgeInsets.only(right: 6),
    decoration: BoxDecoration(color: c, shape: BoxShape.circle),
  );

  Widget _body(_Data d) {
    final shown = _tab == 0
        ? _sensors
        : (_tab == 1 ? [_temperature] : [_humidity, _ambient]);
    final narrow = MediaQuery.sizeOf(context).width < 360;
    final detailChartHeight = narrow ? 215.0 : 235.0;
    final overviewChartHeight = narrow ? 190.0 : 205.0;
    final rows = _tab == 1 ? const [0] : const [1, 2];
    return Column(
      children: [
        if (d.missingHours > 0) ...[
          PrismStatusBanner(
            tone: StatusTone.warning,
            icon: Icons.warning_amber_rounded,
            title: 'Some monitoring periods have incomplete data',
            message: monitoringMissingHoursMessage(d.missingHours),
          ),
          const SizedBox(height: 14),
        ],
        _keyStatsCard(d, shown),
        if (_tab == 0) ...[
          _card([
            _cardHeading(
              Icons.show_chart,
              context.prism.info,
              'Sensor trends',
              'Each sensor has its own chart and scale · $_rangeText',
            ),
            for (final s in _sensors) ...[
              const SizedBox(height: 18),
              _overviewSensorHeader(d, s),
              const SizedBox(height: 6),
              _Chart(
                data: d,
                sensors: [s],
                height: overviewChartHeight,
                description: _chartDescription(d, [s]),
                onRunTap: _showRun,
              ),
            ],
            const SizedBox(height: 4),
            _markerKey(),
          ]),
          _allInsight(d),
          _changeCard(d, const [0, 1, 2]),
        ] else ...[
          _currentCard(shown),
          for (final s in shown)
            _card([
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: s.color.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.show_chart, size: 20, color: s.color),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _title('${s.name} trend'),
                        const SizedBox(height: 2),
                        _small(
                          '$_rangeText · plotted $_bucketText averages · ${s.unit} ·'
                          ' Preferred ${_prefText(s)}',
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'About this chart',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _showInfo(s),
                    icon: Icon(Icons.info_outline, size: 20, color: _muted),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _Chart(
                data: d,
                sensors: [s],
                height: detailChartHeight,
                description: _chartDescription(d, [s]),
                onRunTap: _showRun,
              ),
              const SizedBox(height: 10),
              _insight(d, s),
            ]),
          _markerKey(),
          _changeCard(d, rows),
        ],
      ],
    );
  }

  Widget _overviewSensorHeader(_Data d, _Sensor s) {
    final pct = _inRangePct(d, s);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _dot(s.color),
            Expanded(
              child: Text(
                s.name,
                style: PrismText.body.copyWith(
                  fontWeight: FontWeight.w700,
                  color: _text,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        _small(
          'Preferred ${_prefText(s)}'
          '${pct == null ? '' : ' · $pct% of plotted $_bucketText periods were inside the preferred range'}',
        ),
      ],
    );
  }

  Widget _keyStatsCard(_Data d, List<_Sensor> shown) {
    return PrismCard(
      margin: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardHeading(
            Icons.insights_outlined,
            context.prism.info,
            'Key statistics',
            'Average, lowest and highest recorded values · $_rangeText',
          ),
          const SizedBox(height: 14),
          for (var i = 0; i < shown.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            _statCard(d, shown[i]),
          ],
        ],
      ),
    );
  }

  Widget _statCard(_Data d, _Sensor s) {
    final st = d.stats[s]!;
    final avg = st.avg;
    final status = monitoringAverageStatus(
      avg,
      low: s.prefLow,
      high: s.prefHigh,
    );
    final statusText = status == null
        ? 'No valid readings'
        : monitoringAverageStatusLabel(status);
    final toneColor = status == null
        ? _muted
        : status == MonitoringRangeStatus.inRange
        ? context.prism.success
        : context.prism.danger;
    final statusIcon = status == null
        ? Icons.info_outline
        : status == MonitoringRangeStatus.inRange
        ? Icons.check_circle
        : Icons.warning_amber_rounded;
    final canOpen = _tab == 0;
    final content = Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.prism.surfaceAlt,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.prism.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _dot(s.color),
              Expanded(
                child: Text(
                  s.name,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: _text,
                  ),
                ),
              ),
              if (canOpen) Icon(Icons.chevron_right, size: 20, color: _muted),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _pill(statusText, toneColor, statusIcon),
              _small('Preferred ${_prefText(s)}'),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _statValue(
                'Average',
                avg == null ? '--' : s.format(avg),
                highlight: true,
                color: s.color,
              ),
              _statValue(
                'Lowest recorded',
                st.min == null ? '--' : s.format(st.min!),
              ),
              _statValue(
                'Highest recorded',
                st.max == null ? '--' : s.format(st.max!),
              ),
            ],
          ),
        ],
      ),
    );
    final semanticsLabel =
        '${s.name}. Average '
        '${avg == null ? 'no data' : s.format(avg)}, lowest recorded '
        '${st.min == null ? 'no data' : s.format(st.min!)}, highest recorded '
        '${st.max == null ? 'no data' : s.format(st.max!)}. '
        '$statusText. Preferred ${_prefText(s)}.';
    final semantics = Semantics(
      container: true,
      button: canOpen,
      label: semanticsLabel,
      hint: canOpen ? 'Tap to open ${s.name} trend details.' : null,
      excludeSemantics: true,
      child: content,
    );
    if (!canOpen) return semantics;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(() => _tab = s == _temperature ? 1 : 2),
        child: semantics,
      ),
    );
  }

  Widget _statValue(
    String label,
    String value, {
    bool highlight = false,
    Color? color,
  }) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _small(label),
        const SizedBox(height: 3),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            style: TextStyle(
              fontSize: highlight ? 18 : 16,
              fontWeight: FontWeight.w700,
              color: color ?? _text,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    ),
  );

  String _chartDescription(_Data d, List<_Sensor> sensors) {
    final period = '${_stamp(d.from)} to ${_stamp(d.to)}';
    final parts = <String>[];
    for (final s in sensors) {
      final st = d.stats[s]!;
      final avg = st.avg;
      final status = monitoringAverageStatus(
        avg,
        low: s.prefLow,
        high: s.prefHigh,
      );
      final pct = _inRangePct(d, s);
      final summary = avg == null
          ? 'no readings'
          : 'average ${s.format(avg)}, lowest recorded '
                '${s.format(st.min!)}, highest recorded ${s.format(st.max!)}. '
                '${status == null ? '' : '${monitoringAverageStatusLabel(status)}. '}'
                '${pct == null ? '' : '$pct% of plotted $_bucketText periods were inside the preferred range (${_prefText(s)}).'}';
      parts.add('${s.name}: $summary');
    }
    return '${sensors.length == 1 ? sensors.first.name : 'Sensor'} chart '
        'from $period. ${parts.join(' ')}';
  }

  // ── Small building blocks ──────────────────────────────────────────────────

  String get _sinceText => const [
    'so far today',
    'in the last 7 days',
    'in the last 30 days',
    'in this custom range',
  ][_range];
  String get _bucketText =>
      _bucketName(_bucketFor(_range, _customStart, _customEnd));
  String _when(DateTime t) => _range == 0 ? _hm(t) : _stamp(t);
  String _prefText(_Sensor s) =>
      monitoringPreferredRangeText(s.prefLow, s.prefHigh, s.unit);

  /// Counts plotted period averages that fall inside the preferred range.
  ({int inside, int total, int? pct}) _plottedRangeStats(_Data d, _Sensor s) {
    final pts = d.series[s]!;
    var inside = 0;
    for (final p in pts) {
      if (monitoringRangeStatus(p.value, s.prefLow, s.prefHigh) ==
          MonitoringRangeStatus.inRange) {
        inside++;
      }
    }
    return (
      inside: inside,
      total: pts.length,
      pct: monitoringPlottedInRangePercent(
        pts.map((p) => p.value),
        low: s.prefLow,
        high: s.prefHigh,
      ),
    );
  }

  int? _inRangePct(_Data d, _Sensor s) => _plottedRangeStats(d, s).pct;

  Widget _pill(String text, Color c, IconData? icon) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    decoration: BoxDecoration(
      color: c.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 14, color: c),
          const SizedBox(width: 4),
        ],
        Flexible(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.2,
              fontWeight: FontWeight.w700,
              color: c,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _iconBadge(IconData icon, Color c) => CircleAvatar(
    radius: 20,
    backgroundColor: c.withValues(alpha: 0.15),
    child: Icon(icon, color: c, size: 22),
  );

  Widget _body2(String t) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text(t, style: TextStyle(fontSize: 14.5, height: 1.4, color: _text)),
  );

  Widget _detail(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _small(label),
        const SizedBox(height: 1),
        Text(
          value,
          style: TextStyle(fontSize: 13.5, height: 1.4, color: _text),
        ),
      ],
    ),
  );

  Widget _hint(IconData icon, String text) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: _muted),
        const SizedBox(width: 8),
        Expanded(child: _small(text)),
      ],
    ),
  );

  Widget _sectionTitle(String t) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 6),
    child: Text(
      t,
      style: PrismText.cardTitle.copyWith(fontSize: 16, color: _text),
    ),
  );

  /// Tinted explanation box: headline, short text, optional "Details".
  Widget _tint(
    Color accent,
    IconData icon,
    String head,
    List<Widget> body, {
    Widget? badge,
    List<Widget> details = const [],
  }) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: _isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: accent, size: 24),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  head,
                  style: TextStyle(
                    fontSize: 16,
                    height: 1.3,
                    fontWeight: FontWeight.w700,
                    color: _text,
                  ),
                ),
              ),
            ],
          ),
          if (badge != null)
            Padding(padding: const EdgeInsets.only(top: 10), child: badge),
          ...body,
                 if (details.isNotEmpty)
            Theme(
              data: Theme.of(
                context,
              ).copyWith(dividerColor: Colors.transparent),
              child: Material(
                type: MaterialType.transparency,
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: EdgeInsets.zero,
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  title: Text(
                    'Details',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: _text,
                    ),
                  ),
                  children: details,
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _pumpLine(_Data d) {
    if (!d.sprinklerAvailable) {
      return 'Sprinkler activity is unavailable because this account cannot '
          'read sprinkler history.';
    }
    if (d.sprinklerError != null) {
      return 'Sprinkler activity could not be loaded: ${d.sprinklerError}';
    }
    final summary = d.sprinklerSummary;
    if (summary == null) {
      return 'Sprinkler activity is unavailable for this range.';
    }
    if (summary.runs.isEmpty) {
      return 'No sprinkler runs were recorded $_sinceText.';
    }
    final n = summary.runs.length;
    final duration = formatSprinklerDuration(summary.totalWateringDuration);
    final incomplete = summary.durationIncomplete
        ? ' The total is incomplete because some runs are still running or do '
              'not have confirmed start and end times.'
        : '';
    return 'The sprinkler ran $n ${n == 1 ? 'time' : 'times'} $_sinceText, '
        '$duration of watering time in total.$incomplete Each run is a shaded band on the charts.';
  }

  // ── Description of ONE sensor graph (Temperature / Humidity / Air) ────────

  Widget _insight(_Data d, _Sensor s) {
    final pts = d.series[s]!;
    final st = d.stats[s]!;
    final avg = st.avg;
    if (pts.isEmpty || avg == null) {
      final title = _range == 0 ? 'No readings yet' : 'No readings in this range';
      return _tint(_muted, Icons.info_outline, title, [
        _body2(
          'No ${s.name.toLowerCase()} readings were saved $_sinceText, so there is nothing to explain.',
        ),
      ]);
    }

    final first = pts.first, last = pts.last;
    var hi = first, lo = first;
    for (final p in pts) {
      if (p.value > hi.value) hi = p;
      if (p.value < lo.value) lo = p;
    }
    final direction = monitoringTrendDirection(
      firstHalfAverage: st.firstAvg,
      secondHalfAverage: st.secondAvg,
      unit: s.unit,
    );
    final IconData icon = switch (direction) {
      TrendDirection.rising => Icons.trending_up,
      TrendDirection.falling => Icons.trending_down,
      TrendDirection.stable => Icons.trending_flat,
      TrendDirection.unavailable =>
        pts.length < 2 ? Icons.timeline : Icons.remove,
    };
    final head = '${s.name}: ${monitoringTrendLabel(direction)}';

    final status = monitoringAverageStatus(
      avg,
      low: s.prefLow,
      high: s.prefHigh,
    )!;
    final good = status == MonitoringRangeStatus.inRange;
    final statusText = monitoringAverageStatusLabel(status);
    final rangeStats = _plottedRangeStats(d, s);
    final rangeExplanation = monitoringPlottedInRangeExplanation(
      inside: rangeStats.inside,
      total: rangeStats.total,
      periodLabel: _bucketText,
    );
    final trendExplanation =
        st.firstAvg != null && st.secondAvg != null
        ? 'First-half average was ${s.format(st.firstAvg!)} and second-half '
              'average was ${s.format(st.secondAvg!)}.'
        : 'Trend needs valid readings in both halves of the range.';

    return _tint(
      s.color,
      icon,
      head,
      [
        _body2(
          'First plotted period average was ${s.format(first.value)} around ${_when(first.time)}. '
          'Latest plotted period average is ${s.format(last.value)} around ${_when(last.time)}. '
          '$trendExplanation',
        ),
      ],
      badge: Align(
        alignment: Alignment.centerLeft,
        child: _pill(
          statusText,
          good ? context.prism.success : context.prism.danger,
          good ? Icons.check_circle : Icons.warning_amber_rounded,
        ),
      ),
      details: [
        _detail(
          'Average',
          '${s.format(avg)}. $statusText (${_prefText(s)}). $rangeExplanation',
        ),
        _detail(
          'Highest recorded reading',
          st.max == null ? '--' : s.format(st.max!),
        ),
        _detail(
          'Lowest recorded reading',
          st.min == null ? '--' : s.format(st.min!),
        ),
        _detail(
          'Highest plotted period average',
          '${s.format(hi.value)} around ${_when(hi.time)}',
        ),
        _detail(
          'Lowest plotted period average',
          '${s.format(lo.value)} around ${_when(lo.time)}',
        ),
        _detail('Trend', monitoringTrendLabel(direction)),
        _detail('Period', '${_stamp(d.from)} to ${_stamp(d.to)}'),
        _detail(
          'How it is calculated',
          'Each point is a $_bucketText average of the sensor readings. '
              '${st.count} readings were counted $_sinceText, and missing '
              'periods were not filled with zeros.',
        ),
        _detail('Sprinkler', _pumpLine(d)),
      ],
    );
  }

  // ── Description of the combined "All" graph ───────────────────────────────

  Widget _sensorLine(_Data d, _Sensor s) {
    final st = d.stats[s]!;
    final avg = st.avg;
    var badge = 'No valid readings';
    var color = _muted;
    var text = 'No readings were saved $_sinceText.';
    final status = monitoringAverageStatus(
      avg,
      low: s.prefLow,
      high: s.prefHigh,
    );
    if (status != null) {
      final inRange = status == MonitoringRangeStatus.inRange;
      badge = monitoringAverageStatusLabel(status);
      color = inRange ? context.prism.success : context.prism.danger;
      text = inRange
          ? 'Average within preferred range (${_prefText(s)}).'
          : '${monitoringAverageStatusLabel(status)} (${_prefText(s)}).';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 4), child: _dot(s.color)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.name,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: _text,
                  ),
                ),
                const SizedBox(height: 2),
                _small(text),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Flexible(child: _pill(badge, color, null)),
        ],
      ),
    );
  }

  Widget _allInsight(_Data d) => _card([
    _cardHeading(
      Icons.lightbulb_outline,
      context.prism.info,
      'What these charts show',
      'Sprinkler activity and quick notes · $_rangeText',
    ),
    const SizedBox(height: 12),
    Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.prism.pump.withValues(alpha: _isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: context.prism.pump.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.water_drop, size: 19, color: context.prism.pump),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Sprinkler activity',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: _text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _pumpLine(d),
                  style: TextStyle(fontSize: 13.5, height: 1.4, color: _text),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
    const SizedBox(height: 8),
    for (final s in _sensors) _sensorLine(d, s),
    const SizedBox(height: 4),
    _hint(
      Icons.show_chart,
      'Each point is a $_bucketText average. A break means no readings were saved.',
    ),
  ]);

  Widget _markerKey() {
    final c = context.prism;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 14,
            runSpacing: 4,
            children: [
              Text(
                'Sprinkler run markers',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: _text,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 5, height: 16, color: c.pump),
                  const SizedBox(width: 6),
                  Flexible(child: _small('Sprinkler')),
                ],
              ),
            ],
          ),
          const SizedBox(height: 2),
          _small(
            'Shading shows when the sprinkler was running. Tap a shaded band for run details.',
          ),
        ],
      ),
    );
  }

  Widget _currentCard(List<_Sensor> shown) {
    return ValueListenableBuilder(
      valueListenable: LiveSensorService.sensorStatus,
      builder: (context, status, _) => ValueListenableBuilder(
        valueListenable: LiveSensorService.latestData,
        builder: (context, live, _) => _card([
          _cardHeading(
            Icons.sensors,
            context.prism.info,
            shown.length == 1 ? 'Current Reading' : 'Current Readings',
            'Latest live values from the farm sensors',
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final s in shown)
                Expanded(
                  child: _reading(
                    s,
                    status == 'Sensor Offline' ? null : s.read(live),
                  ),
                ),
            ],
          ),
        ]),
      ),
    );
  }

  Widget _reading(_Sensor s, double? v) {
    final inRange = v != null && v >= s.prefLow && v <= s.prefHigh;
    final state = v == null
        ? 'No live reading'
        : inRange
        ? 'Within preferred range'
        : v < s.prefLow
        ? 'Below preferred range'
        : 'Above preferred range';
    final stateColor = v == null
        ? _muted
        : (inRange ? context.prism.success : context.prism.danger);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _dot(s.color),
            Expanded(
              child: Text(
                s.name,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: _text,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        _small(state, color: stateColor),
        _small(s.pref),
        const SizedBox(height: 6),
        Text(
          v == null ? '--' : s.format(v),
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w800,
            color: _text,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  // ── Observed change during runs ───────────────────────────────────────────

  // Average ON -> OFF for one reading row across all runs that have both.
  ({double onAvg, double offAvg, int n, int up, int down, int same})? _compare(
    _Data d,
    int i,
  ) {
    final flat = _flat(_readingRows[i].$4);
    double sumOn = 0, sumOff = 0;
    var n = 0, up = 0, down = 0;
    for (final r in d.runs) {
      final a = r.atOn.at(i), b = r.atOff.at(i);
      if (a == null || b == null) continue;
      sumOn += a;
      sumOff += b;
      n++;
      final diff = b - a;
      if (diff.abs() >= flat) diff > 0 ? up++ : down++;
    }
    if (n == 0) return null;
    return (
      onAvg: sumOn / n,
      offAvg: sumOff / n,
      n: n,
      up: up,
      down: down,
      same: n - up - down,
    );
  }

  Widget _deltaPill(double? d, String unit) {
    if (d == null) return _pill('No comparison', _muted, Icons.remove);
    if (d.abs() < _flat(unit)) {
      return _pill('No real change', _muted, Icons.remove);
    }
    // Direction is descriptive only; it does not imply good or bad status.
    return d > 0
        ? _pill(
            'Rose ${d.toStringAsFixed(1)}$unit',
            context.prism.info,
            Icons.arrow_upward,
          )
        : _pill(
            'Dropped ${(-d).toStringAsFixed(1)}$unit',
            context.prism.info,
            Icons.arrow_downward,
          );
  }

  Widget _val(String label, double? v, String unit) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _small(label),
        Text(
          v == null ? '--' : formatSprinklerReading(v, unit),
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: _text,
          ),
        ),
      ],
    ),
  );

  Widget _changeRow(_Data d, int i) {
    final (name, icon, color, unit) = _readingRows[i];
    final c = _compare(d, i);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: _isDark ? 0.14 : 0.07),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  name,
                  style: TextStyle(fontWeight: FontWeight.bold, color: _text),
                ),
              ),
              if (c != null)
                Flexible(child: _deltaPill(c.offAvg - c.onAvg, unit)),
            ],
          ),
          const SizedBox(height: 10),
          if (c == null)
            _small('No ON/OFF readings were saved for these runs.')
          else ...[
            Row(
              children: [
                _val('Average when ON', c.onAvg, unit),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Icon(Icons.arrow_forward, size: 18, color: _muted),
                ),
                _val('Average when OFF', c.offAvg, unit),
              ],
            ),
            const SizedBox(height: 8),
            _small(
              'Compared in ${c.n} ${c.n == 1 ? 'run' : 'runs'}: lower after the sprinkler in ${c.down}, '
              'higher in ${c.up}, about the same in ${c.same}.',
            ),
          ],
        ],
      ),
    );
  }

  Widget _changeCard(_Data d, List<int> rows) {
    final c = context.prism;
    final summary = d.sprinklerSummary;
    final compared = d.runs
        .where(
          (r) => rows.any((i) => r.atOn.at(i) != null && r.atOff.at(i) != null),
        )
        .length;
    final cardSummary = !d.sprinklerAvailable
        ? 'Sprinkler history is unavailable for this account'
        : d.sprinklerError != null
        ? 'Sprinkler activity could not be loaded'
        : summary == null
        ? 'Sprinkler activity is unavailable for this range'
        : summary.runs.isEmpty
        ? 'No sprinkler runs $_sinceText'
        : '${summary.runs.length} '
                  '${summary.runs.length == 1 ? 'recorded run' : 'recorded runs'} · '
                  '${formatSprinklerDuration(summary.totalWateringDuration)} total'
                  '${summary.durationIncomplete ? ' (incomplete)' : ''} · '
                  '$_rangeText';
    return _card([
      Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: EdgeInsets.zero,
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          leading: _iconBadge(Icons.water_drop, c.pump),
          title: _title('Changes during sprinkler runs'),
          subtitle: _small(cardSummary),
          children: [
            const SizedBox(height: 6),
            if (!d.sprinklerAvailable)
              _tint(_muted, Icons.info_outline, 'Sprinkler activity unavailable', [
                _body2(
                  'Sprinkler activity is unavailable because this account cannot '
                  'read sprinkler history.',
                ),
              ])
            else if (d.sprinklerError != null)
              _tint(
                c.warning,
                Icons.warning_amber_rounded,
                'Could not load sprinkler activity',
                [_body2(d.sprinklerError!)],
              )
            else if (summary == null)
              _tint(_muted, Icons.info_outline, 'Sprinkler activity unavailable', [
                _body2('Sprinkler activity is unavailable for this range.'),
              ])
            else if (summary.runs.isEmpty)
              _tint(_muted, Icons.info_outline, 'No sprinkler runs', [
                _body2('No sprinkler runs were recorded $_sinceText.'),
              ])
            else ...[
              _small(
                'Each run saves readings when the sprinkler turned ON and OFF. '
                'Below are the averages of those readings.',
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _pill(
                    '${summary.runs.length} recorded '
                        '${summary.runs.length == 1 ? 'run' : 'runs'}',
                    c.info,
                    Icons.repeat,
                  ),
                  _pill(
                    'Total ${formatSprinklerDuration(summary.totalWateringDuration)}'
                        '${summary.durationIncomplete ? ' (incomplete)' : ''}',
                    c.pump,
                    Icons.timer,
                  ),
                  _pill(
                    'Scheduled ${summary.automaticRuns}',
                    c.info,
                    Icons.schedule,
                  ),
                  _pill('Manual ${summary.manualRuns}', c.pump, Icons.touch_app),
                  if (summary.unknownModeRuns > 0)
                    _pill(
                      'Unknown mode ${summary.unknownModeRuns}',
                      _muted,
                      Icons.help_outline,
                    ),
                  if (summary.failedRuns > 0)
                    _pill(
                      'Failed ${summary.failedRuns}',
                      c.danger,
                      Icons.error_outline,
                    ),
                  if (summary.observedOnlyRuns > 0)
                    _pill(
                      'Observed-only ${summary.observedOnlyRuns}',
                      _muted,
                      Icons.visibility_outlined,
                    ),
                  if (summary.unknownStatusRuns > 0)
                    _pill(
                      'Unknown status ${summary.unknownStatusRuns}',
                      _muted,
                      Icons.help_outline,
                    ),
                  _pill(
                    '$compared with ON/OFF readings',
                    _muted,
                    Icons.sensors,
                  ),
                ],
              ),
              if (summary.durationIncomplete) ...[
                const SizedBox(height: 10),
                _small(
                  'Total watering time is incomplete: some runs are still '
                  'running, did not apply water, or are missing a confirmed '
                  'start or end time.',
                ),
              ],
              const SizedBox(height: 12),
              for (final i in rows) _changeRow(d, i),
              _small(
                'Weather and other equipment can also affect these readings.',
              ),
              const SizedBox(height: 4),
              _runList(d),
            ],
          ],
        ),
      ),
    ]);
  }

  // ── Recorded runs list ────────────────────────────────────────────────────

  Widget _runList(_Data d) {
    final latest = d.runs.reversed.take(20).toList();
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      shape: const Border(),
      collapsedShape: const Border(),
      title: Text(
        'Recorded runs (${d.runs.length})',
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: _text,
        ),
      ),
      subtitle: _small(
        d.runs.length > 20
            ? 'Showing the latest 20 · tap a run for details'
            : 'Tap a run for details',
      ),
      children: [for (final run in latest) _runTile(run, d.now)],
    );
  }

  Widget _runTile(_Run run, DateTime now) {
    final start = run.displayStart;
    final end = run.end;
    final until = run.ongoing
        ? 'now'
        : end == null
        ? 'end time not recorded'
        : (_sameFarmDay(end, start) ? _hm(end) : _stamp(end));
    final duration = run.appliedDuration(now);
    final durationLabel = duration == null
        ? 'No watering time'
        : '${formatSprinklerDuration(duration)}${run.ongoing ? ' up to now' : ''}';
    final durationColor = duration == null
        ? _muted
        : context.prism.pump;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _showRun(run),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          border: Border.all(color: context.prism.border),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Container(
              width: 4,
              height: 36,
              decoration: BoxDecoration(
                color: context.prism.pump,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    run.startedAt == null
                        ? 'Recorded ${_stamp(start)}'
                        : _stamp(start),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: _text,
                    ),
                  ),
                  _small(
                    '${sprinklerModeLabel(run.mode)} · '
                    '${sprinklerStatusLabel(run.status)} · until $until',
                  ),
                ],
              ),
            ),
            Flexible(
              child: _pill(
                durationLabel,
                durationColor,
                duration == null ? Icons.timer_off_outlined : Icons.timer,
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right, size: 18, color: _muted),
          ],
        ),
      ),
    );
  }

  // ── Run details (opens when a green band or a run is tapped) ───────────────

  Widget _runChangeRow(_Run run, int i) {
    final (name, icon, color, unit) = _readingRows[i];
    final a = run.atOn.at(i), b = run.atOff.at(i);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: _isDark ? 0.14 : 0.07),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  name,
                  style: TextStyle(fontWeight: FontWeight.bold, color: _text),
                ),
              ),
              Flexible(
                child: _deltaPill(a == null || b == null ? null : b - a, unit),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _val('When ON', a, unit),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Icon(Icons.arrow_forward, size: 18, color: _muted),
              ),
              _val('When OFF', b, unit),
            ],
          ),
        ],
      ),
    );
  }

  Widget _readingCard(
    String label,
    IconData icon,
    Color color,
    String time,
    _Reading r, {
    String? note,
  }) {
    final sample = r.sampledAt;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.prism.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: _text,
                  ),
                ),
              ),
              Text(
                time,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: _text,
                ),
              ),
            ],
          ),
          if (sample != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: _small('Historical sample at ${_hms(sample)}'),
            ),
          const Divider(height: 20),
          for (var i = 0; i < _readingRows.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Icon(_readingRows[i].$2, size: 18, color: _readingRows[i].$3),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _readingRows[i].$1,
                      style: TextStyle(color: _text),
                    ),
                  ),
                  Text(
                    r.at(i) == null
                        ? '--'
                        : formatSprinklerReading(r.at(i)!, _readingRows[i].$4),
                    style: TextStyle(fontWeight: FontWeight.bold, color: _text),
                  ),
                ],
              ),
            ),
          if (note != null && note.isNotEmpty)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'Stop reason: $note',
                style: TextStyle(fontSize: 13, color: _text),
              ),
            ),
        ],
      ),
    );
  }

  void _showRun(_Run run) {
    final now = DateTime.now();
    final on = run.displayStart;
    final off = run.ongoing ? null : run.end;
    final status = sprinklerStatusLabel(run.status);
    final statusColor = switch (run.status) {
      RunStatus.completed => context.prism.success,
      RunStatus.interrupted => context.prism.warning,
      RunStatus.failed => context.prism.danger,
      RunStatus.inProgress => context.prism.pump,
      RunStatus.observed || RunStatus.unknown => _muted,
    };
    final mode = sprinklerModeLabel(run.mode);
    final duration = run.appliedDuration(now);
    final durationLabel = duration == null
        ? 'Duration unavailable'
        : 'Duration ${formatSprinklerDuration(duration)}'
              '${run.ongoing ? ' up to now' : ''}';

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: _surface,
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _iconBadge(Icons.water_drop, _pump),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Sprinkler run',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            color: _text,
                          ),
                        ),
                        _small('${_md(on)}, ${_farm(on).year}'),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close, color: _text),
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _pill(
                    mode,
                    context.prism.info,
                    switch (run.mode) {
                      ActivationMode.manual => Icons.touch_app,
                      ActivationMode.automatic => Icons.schedule,
                      ActivationMode.unknown => Icons.help_outline,
                    },
                  ),
                  _pill(
                    durationLabel,
                    duration == null ? _muted : context.prism.pump,
                    duration == null ? Icons.timer_off_outlined : Icons.timer,
                  ),
                  _pill(status, statusColor, null),
                ],
              ),
              if (run.ongoing)
                _small(
                  'This run is still running. Its duration is counted only up '
                  'to now and is not final.',
                ),
              _sectionTitle('What changed during this run'),
              _small(
                'Sensor readings when the sprinkler turned ON compared with when it turned OFF.',
              ),
              const SizedBox(height: 8),
              for (var i = 0; i < _readingRows.length; i++)
                _runChangeRow(run, i),
              if (run.ongoing)
                _small(
                  'The sprinkler is still running, so there are no OFF readings yet.',
                ),
              _sectionTitle('Timeline'),
              _readingCard(
                'Sprinkler turned ON',
                Icons.play_circle,
                context.prism.success,
                run.startedAt == null ? 'Start time not recorded' : _hms(on),
                run.atOn,
              ),
              _readingCard(
                'Sprinkler turned OFF',
                Icons.stop_circle,
                context.prism.danger,
                off == null
                    ? (run.ongoing
                          ? 'Still running'
                          : 'End time not recorded')
                    : (_sameFarmDay(off, on) ? _hms(off) : _stampS(off)),
                run.atOff,
                note: run.stopReason,
              ),
              _small(
                'Weather and other equipment can also affect these readings.',
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showInfo(_Sensor s) => _dialog(
    '${s.name} trend',
    'The preferred range is ${_prefText(s)}. '
        'Each point is the average of the readings in that $_bucketText '
        'period. The in-range percentage counts plotted period averages, not '
        'individual sensor readings.',
  );

  void _dialog(String title, String body) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
}

// ── Chart ────────────────────────────────────────────────────────────────────

const double _leftPad = 52, _rightPad = 14, _topPad = 12, _bottomPad = 32;

void _drawDashedLine(
  Canvas canvas,
  Offset from,
  Offset to,
  Paint paint, {
  double dash = 4,
  double gap = 4,
}) {
  final total = (to - from).distance;
  if (total <= 0) return;
  final dir = (to - from) / total;
  for (double d = 0; d < total; d += dash + gap) {
    final end = math.min(d + dash, total);
    canvas.drawLine(from + dir * d, from + dir * end, paint);
  }
}

class _Chart extends StatefulWidget {
  final _Data data;
  final List<_Sensor> sensors;
  final double height;
  final String description;
  final void Function(_Run) onRunTap;

  const _Chart({
    required this.data,
    required this.sensors,
    required this.height,
    required this.description,
    required this.onRunTap,
  });

  @override
  State<_Chart> createState() => _ChartState();
}

class _ChartState extends State<_Chart> {
  DateTime? _selected;
  bool _dragging = false;
  bool _showTable = false;

  DateTime _timeAt(double dx, double width) {
    final f = ((dx - _leftPad) / (width - _leftPad - _rightPad)).clamp(
      0.0,
      1.0,
    );
    final span = widget.data.to.difference(widget.data.from).inMilliseconds;
    return widget.data.from.add(Duration(milliseconds: (span * f).round()));
  }

  // Closest point to [t], or null when there is no data around that time.
  _Point? _near(_Sensor s, DateTime t) {
    _Point? best;
    var bestMs = widget.data.bucket.inMilliseconds * 2;
    for (final p in widget.data.series[s]!) {
      final ms = p.time.difference(t).inMilliseconds.abs();
      if (ms <= bestMs) {
        best = p;
        bestMs = ms;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.prism;
    final t = _selected;
    DateTime? readoutTime;
    if (t != null) {
      _Point? nearest;
      for (final s in widget.sensors) {
        final point = _near(s, t);
        if (point == null) continue;
        if (nearest == null ||
            point.time.difference(t).abs() <
                nearest.time.difference(t).abs()) {
          nearest = point;
        }
      }
      readoutTime = nearest?.time ?? t;
    }
    var readout = '';
    if (t != null) {
      readout = [
        _stamp(readoutTime!),
        for (final s in widget.sensors)
          '${s.name}: ${_near(s, t) == null ? '--' : s.format(_near(s, t)!.value)}',
      ].join('  ·  ');
    }
    final chart = LayoutBuilder(
      builder: (context, box) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) {
          if (_dragging) return;
          final at = _timeAt(d.localPosition.dx, box.maxWidth);
          // A little slack so short runs are still easy to tap.
          final slack = widget.data.to.difference(widget.data.from) ~/ 80;
          for (final r in widget.data.runs) {
            final interval = r.shadeInterval(widget.data.now);
            if (interval == null) continue;
            final (start, end) = interval;
            if (at.isAfter(start.subtract(slack)) &&
                at.isBefore(end.add(slack))) {
              widget.onRunTap(r);
              return;
            }
          }
          setState(() => _selected = at);
        },
        onDoubleTap: () => setState(() => _selected = null),
        onHorizontalDragStart: (_) => _dragging = true,
        onHorizontalDragUpdate: (d) => setState(
          () => _selected = _timeAt(d.localPosition.dx, box.maxWidth),
        ),
        onHorizontalDragEnd: (_) {
          _dragging = false;
        },
        onHorizontalDragCancel: () => _dragging = false,
        child: CustomPaint(
          size: Size(box.maxWidth, widget.height),
          painter: _ChartPainter(widget.data, widget.sensors, t, isDark),
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Tooltip(
            message: _showTable
                ? 'Show chart view'
                : 'Show plotted period values as a table',
            child: TextButton.icon(
              onPressed: () => setState(() => _showTable = !_showTable),
              icon: Icon(
                _showTable ? Icons.show_chart : Icons.table_rows_outlined,
                size: 16,
              ),
              label: Text(_showTable ? 'Chart view' : 'Table view'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(0, 38),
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
        if (_showTable)
          _ChartTableView(data: widget.data, sensors: widget.sensors)
        else
          Semantics(
            container: true,
            label: widget.description,
            hint:
                'Drag across the chart to inspect values. Tap a sprinkler run band '
                'to open its details. Use Table view for exact values.',
            excludeSemantics: true,
            child: chart,
          ),
        if (!_showTable)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(Icons.touch_app, size: 15, color: c.textSecondary),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Drag across the chart to inspect values. Tap a sprinkler '
                    'band for run details. Use Table view for exact numbers.',
                    style: PrismText.caption.copyWith(color: c.textSecondary),
                  ),
                ),
              ],
            ),
          ),
        if (t != null && !_showTable)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
              decoration: BoxDecoration(
                color: c.surfaceAlt,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        readout,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Clear selected reading',
                    onPressed: () => setState(() => _selected = null),
                    style: IconButton.styleFrom(
                      minimumSize: const Size(36, 36),
                      padding: const EdgeInsets.all(6),
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: Icon(
                      Icons.close,
                      size: 18,
                      color: c.textSecondary,
                      semanticLabel: 'Clear selected reading',
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Accessible alternative to the chart: exact plotted period values.
class _ChartTableView extends StatelessWidget {
  const _ChartTableView({required this.data, required this.sensors});

  final _Data data;
  final List<_Sensor> sensors;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final times = <DateTime>[];
    for (final s in sensors) {
      for (final p in data.series[s]!) {
        times.add(p.time);
      }
    }
    times.sort();
    if (times.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(
          'No plotted period values are available for this range.',
          style: TextStyle(fontSize: 13, color: c.textMuted),
        ),
      );
    }
    final values = <_Sensor, Map<int, double>>{
      for (final s in sensors)
        s: {
          for (final p in data.series[s]!)
            p.time.millisecondsSinceEpoch: p.value,
        },
    };
    final headerStyle = TextStyle(
      fontSize: 12.5,
      fontWeight: FontWeight.w700,
      color: c.textSecondary,
    );
    final cellStyle = TextStyle(fontSize: 13, color: c.textPrimary);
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
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Text('Plotted period', style: headerStyle),
                ),
                for (final s in sensors)
                  Expanded(
                    flex: 2,
                    child: Text(
                      s.name,
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: headerStyle,
                    ),
                  ),
              ],
            ),
          ),
          for (var i = 0; i < times.length; i++) ...[
            if (i > 0) Divider(height: 1, color: c.border),
            Semantics(
              container: true,
              label: [
                _bucketLabel(data, times[i]),
                for (final s in sensors)
                  '${s.name} '
                      '${values[s]![times[i].millisecondsSinceEpoch] == null ? 'no value' : s.format(values[s]![times[i].millisecondsSinceEpoch]!)}',
              ].join(', '),
              excludeSemantics: true,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Text(
                        _bucketLabel(data, times[i]),
                        style: cellStyle,
                      ),
                    ),
                    for (final s in sensors)
                      Expanded(
                        flex: 2,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Text(
                            values[s]![times[i].millisecondsSinceEpoch] == null
                                ? '--'
                                : s.format(
                                    values[s]![times[i]
                                        .millisecondsSinceEpoch]!,
                                  ),
                            textAlign: TextAlign.end,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: c.textPrimary,
                            ),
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

class _ChartPainter extends CustomPainter {
  final _Data data;
  final List<_Sensor> sensors;
  final DateTime? selected;
  final bool isDark;

  _ChartPainter(this.data, this.sensors, this.selected, this.isDark);

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTRB(
      _leftPad,
      _topPad,
      size.width - _rightPad,
      size.height - _bottomPad,
    );
    final spanMs = data.to.difference(data.from).inMilliseconds;
    double x(DateTime t) =>
        plot.left +
        plot.width *
            (t.difference(data.from).inMilliseconds / spanMs).clamp(0.0, 1.0);

    // Axis of a sensor, widened when readings fall outside the normal axis.
    (double, double) axis(_Sensor s) {
      final st = data.stats[s]!;
      return (
        math.min(s.axisLow, ((st.min ?? s.axisLow) / 5).floor() * 5.0),
        math.max(s.axisHigh, ((st.max ?? s.axisHigh) / 5).ceil() * 5.0),
      );
    }

    double y(_Sensor s, double v) {
      final (lo, hi) = axis(s);
      return plot.bottom - plot.height * ((v - lo) / (hi - lo)).clamp(0.0, 1.0);
    }

    void label(
      String text,
      Offset at, {
      double align = 0,
      double fontSize = 12.5,
      Color? color,
    }) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.w500,
            color:
                color ??
                (isDark
                    ? Colors.white.withValues(alpha: 0.78)
                    : const Color(0xFF3B4A5A)),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, at - Offset(tp.width * align, 0));
    }

    final single = sensors.length == 1;
    final pumpColor = isDark ? const Color(0xFF5ED1C6) : _pump;

    final runEdge = Paint()
      ..color = pumpColor
      ..strokeWidth = 1.5;
    for (final r in data.runs) {
      final interval = r.shadeInterval(data.now);
      if (interval == null) continue;
      final (start, end) = interval;
      final left = x(start);
      final right = math.max(x(end), left + 2);
      // Shaded area = pump was ON.
      canvas.drawRect(
        Rect.fromLTRB(left, plot.top, right, plot.bottom),
        Paint()..color = pumpColor.withValues(alpha: 0.18),
      );
      // Solid line at the start time.
      canvas.drawLine(
        Offset(left, plot.top),
        Offset(left, plot.bottom),
        runEdge,
      );
      // Solid line at the stop time (not drawn while the pump is still on).
      if (!r.ongoing) {
        canvas.drawLine(
          Offset(right, plot.top),
          Offset(right, plot.bottom),
          runEdge,
        );
      }
    }

    final grid = Paint()
      ..color = isDark
          ? Colors.white.withValues(alpha: 0.08)
          : Colors.grey.withValues(alpha: 0.25)
      ..strokeWidth = 1;

    // Preferred-range band behind a single-sensor chart.
    if (single) {
      final s = sensors.first;
      final bandTop = y(s, s.prefHigh);
      final bandBottom = y(s, s.prefLow);
      canvas.drawRect(
        Rect.fromLTRB(plot.left, bandTop, plot.right, bandBottom),
        Paint()..color = s.color.withValues(alpha: isDark ? 0.16 : 0.10),
      );
      final bandEdge = Paint()
        ..color = s.color.withValues(alpha: 0.45)
        ..strokeWidth = 1;
      _drawDashedLine(
        canvas,
        Offset(plot.left, bandTop),
        Offset(plot.right, bandTop),
        bandEdge,
      );
      _drawDashedLine(
        canvas,
        Offset(plot.left, bandBottom),
        Offset(plot.right, bandBottom),
        bandEdge,
      );
    }

    final (lo, hi) = single ? axis(sensors.first) : (0.0, 100.0);
    final steps = single ? 5 : 2;
    for (var i = 0; i <= steps; i++) {
      final gy = plot.bottom - plot.height * i / steps;
      canvas.drawLine(Offset(plot.left, gy), Offset(plot.right, gy), grid);
      final v = (lo + (hi - lo) * i / steps).round();
      label(
        single ? '$v${sensors.first.unit}' : '$v',
        Offset(plot.left - 8, gy - 8),
        align: 1,
      );
    }
    final xTicks = plot.width < 185 ? 3 : (plot.width < 270 ? 4 : 5);
    for (var i = 0; i <= xTicks; i++) {
      final gx = plot.left + plot.width * i / xTicks;
      canvas.drawLine(Offset(gx, plot.top), Offset(gx, plot.bottom), grid);
      final t = i == xTicks
          ? data.to
          : data.from.add(Duration(milliseconds: spanMs * i ~/ xTicks));
      final text = _chartAxisTime(t, data.to.difference(data.from));
      label(text, Offset(gx, plot.bottom + 8), align: i / xTicks);
    }

    final hasAnyPoint = sensors.any((s) => data.series[s]!.isNotEmpty);
    if (!hasAnyPoint) {
      final message = 'No readings for this range';
      final tp = TextPainter(
        text: TextSpan(
          text: message,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: isDark
                ? Colors.white.withValues(alpha: 0.72)
                : const Color(0xFF3B4A5A),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset(
          plot.left + (plot.width - tp.width) / 2,
          plot.top + (plot.height - tp.height) / 2,
        ),
      );
    }

    for (final s in sensors) {
      final points = data.series[s]!;
      final paint = Paint()
        ..color = s.color
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      final path = Path();
      for (var i = 0; i < points.length; i++) {
        final p = Offset(x(points[i].time), y(s, points[i].value));
        // Break the line where data is missing.
        final gap =
            i == 0 ||
            points[i].time.difference(points[i - 1].time) > data.bucket * 1.8;
        if (gap) {
          path.moveTo(p.dx, p.dy);
          canvas.drawCircle(p, 1.5, Paint()..color = s.color);
        } else {
          final q = Offset(x(points[i - 1].time), y(s, points[i - 1].value));
          final mx = (p.dx + q.dx) / 2;
          path.cubicTo(mx, q.dy, mx, p.dy, p.dx, p.dy);
        }
      }
      canvas.drawPath(path, paint);
    }

    if (selected != null) {
      final sx = x(selected!);
      final guideColor = isDark ? Colors.white54 : Colors.black45;
      _drawDashedLine(
        canvas,
        Offset(sx, plot.top),
        Offset(sx, plot.bottom),
        Paint()
          ..color = guideColor
          ..strokeWidth = 1,
        dash: 3,
        gap: 3,
      );
      // Marker on each series so the readout is easy to locate.
      for (final s in sensors) {
        _Point? best;
        var bestMs = data.bucket.inMilliseconds * 2;
        for (final p in data.series[s]!) {
          final ms = p.time.difference(selected!).inMilliseconds.abs();
          if (ms <= bestMs) {
            best = p;
            bestMs = ms;
          }
        }
        if (best != null) {
          final o = Offset(x(best.time), y(s, best.value));
          canvas.drawCircle(
            o,
            5,
            Paint()..color = isDark ? const Color(0xFF1A2029) : Colors.white,
          );
          canvas.drawCircle(o, 3.2, Paint()..color = s.color);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.data != data ||
      old.selected != selected ||
      old.isDark != isDark ||
      old.sensors != sensors;
}
