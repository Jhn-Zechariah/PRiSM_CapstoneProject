import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:prism_app/core/services/account_cache_policy.dart';
import 'package:prism_app/features/dashboard/presentation/pages/Dashboard_Screen.dart';
import 'package:prism_app/features/monitoring/data/monitoring_history_store.dart';
import 'package:prism_app/features/monitoring/data/sensor_database.dart';
import 'package:prism_app/features/monitoring/data/today_readings_store.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_controller.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_formatting.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';
import 'package:prism_app/features/sprinkler/data/sprinkler_repository.dart';
import 'package:prism_app/core/widgets/app_top_bar.dart';

const _navy = Color(0xFF17304A);
const _gold = Color(0xFFF5CF5B);
const _pump = Color(0xFF26A69A);

const _up = Color(0xFFC77D1A); // color used when a reading rose

// Same three readings as Sprinkler Logs: name, icon, color, unit.
const _readingRows = <(String, IconData, Color, String)>[
  ('Pig surface temp', Icons.thermostat, Color(0xFFC94A3B), ' °C'),
  ('Humidity', Icons.water_drop, Color(0xFF2F7FC1), '%'),
  ('Air temperature', Icons.air, Color(0xFFE0A526), ' °C'),
];

// Smallest change that counts as a real change.
double _flat(String unit) => unit == '%' ? 1.0 : 0.3;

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

  String format(double v) => '${v.toStringAsFixed(1)} $unit';
  String get pref =>
      'Pref: ${prefLow.round()} – ${prefHigh.round()} $unit';
}

const _temperature = _Sensor(
  name: 'Temperature', unit: '°C',
  liveKey: 'pigBodyTemp', validKey: 'pigBodyTempValid',
  minKey: 'min', maxKey: 'max', sumKey: 'sum', countKey: 'count',
  color: Color(0xFFC94A3B),
  prefLow: 32, prefHigh: 37, axisLow: 30, axisHigh: 40,
  validLow: 0, validHigh: 80,
);

const _humidity = _Sensor(
  name: 'Humidity', unit: '%',
  liveKey: 'ambientHumidity', validKey: 'ambientHumidityValid',
  minKey: 'humMin', maxKey: 'humMax', sumKey: 'humSum', countKey: 'humCount',
  color: Color(0xFF2F7FC1),
  prefLow: 60, prefHigh: 70, axisLow: 50, axisHigh: 100,
  validLow: 1, validHigh: 100,
);

const _ambient = _Sensor(
  name: 'Ambient', unit: '°C',
  liveKey: 'ambientTemp', validKey: 'ambientTempValid',
  minKey: 'tempMin', maxKey: 'tempMax', sumKey: 'tempSum', countKey: 'tempCount',
  color: Color(0xFFE0A526),
  prefLow: 15, prefHigh: 30, axisLow: 10, axisHigh: 40,
  validLow: -39, validHigh: 79,
);

const _sensors = [_temperature, _humidity, _ambient];

// ── Data ─────────────────────────────────────────────────────────────────────

class _Stats {
  double sum = 0;
  int count = 0;
  double? min, max;

  void add(double lo, double hi, double total, int n) {
    if (n <= 0) return;
    sum += total;
    count += n;
    min = min == null ? lo : math.min(min!, lo);
    max = max == null ? hi : math.max(max!, hi);
  }

  double? get avg => count == 0 ? null : sum / count;
}

class _Point {
  final DateTime time;
  final double value;
  const _Point(this.time, this.value);
}

/// Pig surface temp, humidity and air temp saved by the Sprinkler Logs.
class _Reading {
  final double? surface, humidity, air;
  final DateTime? sampledAt;
  const _Reading({this.surface, this.humidity, this.air, this.sampledAt});
  static const none = _Reading();

  double? at(int i) => switch (i) { 0 => surface, 1 => humidity, _ => air };
}

class _Run {
  final DateTime start, end;
  final bool ongoing; // pump is still on right now
  final bool completed; // same rule as Sprinkler Logs
  final String mode; // Manual / Scheduled / Unknown
  final String? stopReason;
  final _Reading atOn, atOff;

  _Run(
    this.start,
    this.end, {
    this.ongoing = false,
    this.completed = false,
    this.mode = 'Unknown',
    this.stopReason,
    this.atOn = _Reading.none,
    this.atOff = _Reading.none,
  });

  Duration get length => end.difference(start);
}

class _CacheEntry {
  final String key;
  final Future<_Data> future;
  _CacheEntry(this.key, this.future);
}


class _Data {
  DateTime from = DateTime.now(), to = DateTime.now();
  Duration bucket = const Duration(hours: 1);
  final series = <_Sensor, List<_Point>>{for (final s in _sensors) s: []};
  final stats = <_Sensor, _Stats>{for (final s in _sensors) s: _Stats()};
  List<_Run> runs = [];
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

const _ranges = ['Today', 'Week', 'Month', 'Custom'];

// Point size for a range. Custom picks it from how long the range is.
Duration _bucketFor(int range, DateTime? s, DateTime? e) {
  if (range == 3 && s != null && e != null) {
    final h = e.difference(s).inHours;
    if (h <= 36) return const Duration(hours: 1);
    if (h <= 24 * 8) return const Duration(hours: 3);
    return const Duration(hours: 12);
  }
  return _buckets[range > 2 ? 2 : range];
}

String _bucketName(Duration b) =>
    b.inHours == 1 ? 'hourly' : '${b.inHours}-hour';
    
const _rangeLengths = [
  Duration(hours: 24),
  Duration(days: 7),
  Duration(days: 30),
];
// Width of one plotted point for each range.
const _buckets = [
  Duration(hours: 1),
  Duration(hours: 3),
  Duration(hours: 12),
];

Future<_Data> _loadData(
  int range,
  SprinklerController? controller, {
  DateTime? customStart,
  DateTime? customEnd,
}) async {
  final now = DateTime.now();
  final DateTime from, to;
  if (range == 0) {
    from = DateTime(now.year, now.month, now.day);
    to = DateTime(now.year, now.month, now.day + 1);
  } else if (range == 1) {
    final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
    from = monday;
    to = DateTime(monday.year, monday.month, monday.day + 7);
  } else if (range == 3 && customStart != null && customEnd != null) {
    from = customStart;
    to = customEnd;
  } else {
    from = DateTime(now.year, now.month, 1);
    to = DateTime(now.year, now.month + 1, 1);
  }
  final data = _Data()
    ..to = to
    ..from = from
    ..bucket = _bucketFor(range, customStart, customEnd);

  // Last moment that can have readings.
  final limit = to.isBefore(now) ? to : now;

  final bucketMs = data.bucket.inMilliseconds;
  final sums = <_Sensor, Map<int, _Stats>>{for (final s in _sensors) s: {}};

  void add(_Sensor s, DateTime t, double lo, double hi, double total, int n) {
    final i = t.difference(data.from).inMilliseconds ~/ bucketMs;
    data.stats[s]!.add(lo, hi, total, n);
    sums[s]!.putIfAbsent(i, _Stats.new).add(lo, hi, total, n);
  }

  void addRaw(DateTime timestamp, Map<String, dynamic> reading) {
    for (final sensor in _sensors) {
      final value = sensor.read(reading);
      if (value != null) add(sensor, timestamp, value, value, value, 1);
    }
  }

  const hour = Duration(hours: 1);
  const tick = Duration(milliseconds: 1);
  final currentHour = DateTime(now.year, now.month, now.day, now.hour);
  final firstHour = DateTime(from.year, from.month, from.day, from.hour);
  final historyEnd = limit.isBefore(currentHour) ? limit : currentHour;

  // Read adjacent gaps together. The archive uses an exclusive cursor and
  // inclusive upper bound, so convert the chart's [start, end) range.
  Future<void> fillFromArchive(DateTime start, DateTime end) async {
    var cursor = start.subtract(tick);
    final through = end.subtract(tick);
    const pageSize = 1000;
    while (true) {
      final page = await sensorHistoryPage(cursor, through, limit: pageSize);
      for (final reading in page) {
        final timestamp = (reading['timestamp'] as Timestamp).toDate();
        addRaw(timestamp, reading);
        cursor = timestamp;
      }
      if (page.length < pageSize) return;
    }
  }

  if (from.isBefore(historyEnd)) {
    final summaries = await MonitoringHistoryStore.hourly(firstHour, historyEnd);
    DateTime? gapStart;
    for (var h = firstHour; h.isBefore(historyEnd); h = h.add(hour)) {
      final nextHour = h.add(hour);
      final summary = summaries[h.millisecondsSinceEpoch];
      if (h.isBefore(from) || nextHour.isAfter(historyEnd) || summary == null) {
        gapStart ??= h.isBefore(from) ? from : h;
        continue;
      }
      if (gapStart != null) {
        await fillFromArchive(gapStart, h);
        gapStart = null;
      }
      final midpoint = h.add(const Duration(minutes: 30));
      for (final s in _sensors) {
        final lo = (summary[s.minKey] as num?)?.toDouble();
        final hi = (summary[s.maxKey] as num?)?.toDouble();
        final total = (summary[s.sumKey] as num?)?.toDouble();
        final n = (summary[s.countKey] as num?)?.toInt() ?? 0;
        if (lo == null || hi == null || total == null || n <= 0) continue;
        add(s, midpoint, lo, hi, total, n);
      }
    }
    if (gapStart != null) await fillFromArchive(gapStart, historyEnd);
  }

  final liveStart = from.isAfter(currentHour) ? from : currentHour;
  if (range == 3 && liveStart.isBefore(limit)) {
    await fillFromArchive(liveStart, limit);
  } else if (range != 3 && !limit.isBefore(liveStart) && liveStart.isBefore(to)) {
    // The shared store can serve the open hour from the ESP32 on the LAN.
    final readings = await TodayReadingsStore.readingsAfter(
      liveStart.subtract(tick),
    );
    for (final reading in readings) {
      if (reading.ts.isBefore(liveStart) ||
          !reading.ts.isBefore(to) ||
          reading.ts.isAfter(limit)) {
        continue;
      }
      addRaw(reading.ts, reading.data);
    }
  }

  for (final s in _sensors) {
    final keys = sums[s]!.keys.toList()..sort();
    for (final i in keys) {
      final mid = data.from.add(Duration(milliseconds: i * bucketMs + bucketMs ~/ 2));
      data.series[s]!.add(
        _Point(mid.isAfter(limit) ? limit : mid, sums[s]![i]!.avg!),
      );
    }
  }

  try {
    data.runs = await _loadRuns(
      data.from,
      now,
      controller: controller,
      until: range == 3 ? data.to : null,
    );
  } catch (e) {
    debugPrint('[Analytics] pump runs failed: $e');
  }
  return data;
}

Future<List<_Run>> _loadRuns(
  DateTime from,
  DateTime to, {
  SprinklerController? controller,
  DateTime? until,
}) async {
  if (controller == null) return [];
  final result = await controller.repository
      .watchRuns(from: from, until: until, limit: null)
      .firstWhere((r) => r.value != null)
      .timeout(const Duration(seconds: 15));

  final runs = <_Run>[];
  for (final r in result.value!) {
    final start = r.startedAt;
    if (start == null) continue;
    final end = r.duration != null
        ? start.add(r.duration!)
        : (r.completedAt ?? r.observedOffAt);
    final ongoing =
        end == null && to.difference(start) < const Duration(minutes: 30);
    runs.add(
      _Run(
        start,
        end ?? (ongoing ? to : start),
        ongoing: ongoing,
        completed: (r.completedAt ?? r.observedOffAt) != null,
        mode: switch (r.mode.name) {
          'manual' => 'Manual',
          'automatic' => 'Scheduled',
          _ => 'Unknown',
        },
        stopReason: r.stopReason,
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
    );
  }
  runs.sort((a, b) => a.start.compareTo(b.start));
  return runs;
}

// ── Formatting ───────────────────────────────────────────────────────────────

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String _hm(DateTime t) {
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  final m = t.minute.toString().padLeft(2, '0');
  return '$h:$m ${t.hour < 12 ? 'AM' : 'PM'}';
}
String _md(DateTime t) => '${_months[t.month - 1]} ${t.day}';
String _stamp(DateTime t) => '${_md(t)}, ${_hm(t)}';
// With seconds, like the Sprinkler Logs (3:52:20 AM).
String _hms(DateTime t) =>
    _hm(t).replaceFirst(' ', ':${t.second.toString().padLeft(2, '0')} ');
String _stampS(DateTime t) => '${_md(t)}, ${_hms(t)}';

// Philippines time (UTC+8), same as the farm.
DateTime _farm(DateTime t) => t.toUtc().add(const Duration(hours: 8));

// ── Screen ───────────────────────────────────────────────────────────────────

class AnalyticsScreen extends StatefulWidget {
  final SprinklerController? controller;
  const AnalyticsScreen({super.key, this.controller});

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

  // Today reloads every 15 minutes, Week and Month once per hour.
    String _keyFor(int range) {
    if (range == 3) {
      return '3-${_customStart?.millisecondsSinceEpoch}-${_customEnd?.millisecondsSinceEpoch}';
    }
    final n = DateTime.now();
    final slot = range == 0 ? n.minute ~/ 15 : 0;
    return '$range-${n.year}-${n.month}-${n.day}-${n.hour}-$slot';
  }

  // Used only when the session cache is not allowed, so rebuilds don't reload.
  final _local = <int, Future<_Data>>{};

  Future<_Data> _load(int range, {bool force = false}) {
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
    future.then((_) {}, onError: (_) {
      if (_cache[range]?.future == future) _cache.remove(range);
    });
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
  Color get _text => _isDark ? Colors.white : _navy;
  Color get _muted => _isDark ? Colors.white60 : Colors.grey.shade600;
  Color get _surface => _isDark ? const Color(0xFF1E1E1E) : Colors.white;

    String get _rangeText =>
      const ['today', 'this week', 'this month', 'the custom range'][_range];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _isDark ? const Color(0xFF121212) : const Color(0xFFF4F7FB),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              _header(),
              const SizedBox(height: 20),
                            _rangeSelector(),
              if (_range == 3 && _customStart != null && _customEnd != null) ...[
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
                    return const Padding(
                      padding: EdgeInsets.all(60),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  if (snap.hasError) {
                    debugPrint('[Analytics] load failed: ${snap.error}');
                    return _card([
                      Text('Could not load data.', style: TextStyle(color: _text)),
                      TextButton(onPressed: _refresh, child: const Text('Retry')),
                    ]);
                  }
                  return _body(snap.data!);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

    Widget _header() =>
      const AppTopBar(title: 'Analytics', showBackButton: true);

    Widget _choice(
    String label,
    bool selected,
    VoidCallback onTap, {
    double radius = 14,
    IconData? icon,
  }) {
    final color = selected ? _gold : _text;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        decoration: BoxDecoration(
          color: selected ? _navy : Colors.transparent,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: selected ? _navy : Colors.grey.withValues(alpha: 0.25),
          ),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 14, color: color),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _rangeSelector() => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: _surface,
      borderRadius: BorderRadius.circular(30),
      border: Border.all(color: Colors.grey.withValues(alpha: 0.3)),
    ),
    child: Row(
      children: [
        for (var i = 0; i < _ranges.length; i++)
          Expanded(
            flex: const [3, 2, 2, 3][i],
            child: _choice(
              _ranges[i],
              _range == i,
              () => _onRangeTap(i),
              radius: 24,
              icon: i == 3 ? Icons.date_range : null,
            ),
          ),
      ],
    ),
  );

  Future<void> _onRangeTap(int i) async {
    if (i == 3) {
      await _pickCustom();
    } else {
      setState(() => _range = i);
    }
  }

  Future<void> _pickCustom() async {
    final picked = await showModalBottomSheet<DateTimeRange>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _AnalyticsRangeSheet(
        initialStart: _customStart,
        initialEnd: _customEnd,
      ),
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

  Widget _customBanner() => InkWell(
    borderRadius: BorderRadius.circular(12),
    onTap: _pickCustom,
    child: Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: (_isDark ? _gold : _navy).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: (_isDark ? _gold : _navy).withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.schedule, size: 16, color: _isDark ? _gold : _navy),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${_stamp(_customStart!)}  →  ${_stamp(_customEnd!)}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: _text,
              ),
            ),
          ),
          Icon(Icons.edit, size: 14, color: _muted),
        ],
      ),
    ),
  );

  Widget _tabSelector() {
    const labels = ['All', 'Temperature', 'Humidity & Ambient'];
    return Row(
      children: [
        for (var i = 0; i < labels.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(
            flex: const [2, 4, 5][i],
            child: _choice(labels[i], _tab == i, () => setState(() => _tab = i)),
          ),
        ],
      ],
    );
  }

  Widget _card(List<Widget> children) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 16),
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: _surface,
      borderRadius: BorderRadius.circular(18),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.06),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ],
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
  );

  Text _title(String t) => Text(
    t,
    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: _text),
  );

  Text _small(String t, {Color? color}) =>
      Text(t, style: TextStyle(fontSize: 12, color: color ?? _muted));

  Widget _dot(Color c) => Container(
    width: 10,
    height: 10,
    margin: const EdgeInsets.only(right: 6),
    decoration: BoxDecoration(color: c, shape: BoxShape.circle),
  );

    Widget _body(_Data d) {
    if (_tab == 0) {
      return Column(
        children: [
          _card([
            _title('All Sensor Trends'),
            _small('Each sensor uses its own scale · $_rangeText'),
            const SizedBox(height: 10),
            Wrap(
              spacing: 16,
              children: [
                for (final s in _sensors)
                  Row(mainAxisSize: MainAxisSize.min, children: [_dot(s.color), _small(s.name)]),
              ],
            ),
            const SizedBox(height: 10),
            _Chart(data: d, sensors: _sensors, height: 240, onRunTap: _showRun),
            _markerKey(),
          ]),
          _allInsight(d),
          _card([
            _title('Farm Summary'),
            const SizedBox(height: 8),
            for (final s in _sensors)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: InkWell(
                  onTap: () => setState(() => _tab = s == _temperature ? 1 : 2),
                  child: Row(
                    children: [
                      _dot(s.color),
                      Expanded(child: Text(s.name, style: TextStyle(color: _text))),
                      _small(d.stats[s]!.avg == null ? 'No data' : 'Avg ${s.format(d.stats[s]!.avg!)}'),
                      Icon(Icons.chevron_right, size: 18, color: _muted),
                    ],
                  ),
                ),
              ),
          ]),
          _changeCard(d, const [0, 1, 2]),
        ],
      );
    }

    final shown = _tab == 1 ? [_temperature] : [_humidity, _ambient];
    final rows = _tab == 1 ? const [0] : const [1, 2];
    return Column(
      children: [
        _currentCard(shown),
        for (final s in shown)
          _card([
            Row(
              children: [
                Expanded(child: _title('${s.name} trend')),
                GestureDetector(
                  onTap: () => _showInfo(s),
                  child: Icon(Icons.info, size: 18, color: _muted),
                ),
              ],
            ),
            _small('$_rangeText · actual ${s.unit} · ${s.pref}'),
            const SizedBox(height: 10),
            _Chart(data: d, sensors: [s], height: 180, onRunTap: _showRun),
            const SizedBox(height: 8),
            _small(
              d.stats[s]!.count == 0
                  ? 'No history for this range.'
                  : 'Avg: ${s.format(d.stats[s]!.avg!)}  •  Min: ${s.format(d.stats[s]!.min!)}  •  Max: ${s.format(d.stats[s]!.max!)}',
            ),
            _insight(d, s),
          ]),
        _markerKey(),
        _changeCard(d, rows),
      ],
    );
  }

    // ── Small building blocks ──────────────────────────────────────────────────

   String get _sinceText => const [
    'so far today',
    'so far this week',
    'so far this month',
    'in this custom range',
  ][_range];
  String get _bucketText =>
      _bucketName(_bucketFor(_range, _customStart, _customEnd));
  String _when(DateTime t) => _range == 0 ? _hm(t) : _stamp(t);
  String _prefText(_Sensor s) => '${s.prefLow.round()} – ${s.prefHigh.round()} ${s.unit}';
  String _avgState(_Sensor s, double avg) =>
      avg < s.prefLow ? 'below' : (avg > s.prefHigh ? 'above' : 'within');

  int? _inRangePct(_Data d, _Sensor s) {
    final pts = d.series[s]!;
    if (pts.isEmpty) return null;
    final n = pts.where((p) => p.value >= s.prefLow && p.value <= s.prefHigh).length;
    return (n * 100 / pts.length).round();
  }

  Widget _pill(String text, Color c, IconData? icon) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(
      color: c.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[Icon(icon, size: 13, color: c), const SizedBox(width: 4)],
        Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c)),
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
    child: Text(t, style: TextStyle(fontSize: 14, height: 1.35, color: _text)),
  );

  Widget _detail(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _small(label),
        Text(value, style: TextStyle(fontSize: 13, color: _text)),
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
    padding: const EdgeInsets.only(top: 12, bottom: 4),
    child: Text(t, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: _text)),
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
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: _isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: accent, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  head,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: _text),
                ),
              ),
            ],
          ),
          if (badge != null) Padding(padding: const EdgeInsets.only(top: 8), child: badge),
          ...body,
          if (details.isNotEmpty)
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                title: Text('Details', style: TextStyle(fontWeight: FontWeight.bold, color: _text)),
                children: details,
              ),
            ),
        ],
      ),
    );
  }

  String _pumpLine(_Data d) {
    if (d.runs.isEmpty) return 'The water pump did not run $_sinceText.';
    final total = d.runs.fold<Duration>(Duration.zero, (a, r) => a + r.length);
    final n = d.runs.length;
    return 'The water pump ran $n ${n == 1 ? 'time' : 'times'} $_sinceText, '
        '${formatSprinklerDuration(total)} in total. Each run is a green band on the graph.';
  }

  // ── Description of ONE sensor graph (Temperature / Humidity / Ambient) ─────

  Widget _insight(_Data d, _Sensor s) {
    final pts = d.series[s]!;
    final st = d.stats[s]!;
    final avg = st.avg;
    if (pts.isEmpty || avg == null) {
      return _tint(_muted, Icons.info_outline, 'No readings yet', [
        _body2('No ${s.name.toLowerCase()} readings were saved $_sinceText, so there is nothing to explain yet.'),
      ]);
    }

    final first = pts.first, last = pts.last;
    var hi = first, lo = first, inRange = 0;
    for (final p in pts) {
      if (p.value > hi.value) hi = p;
      if (p.value < lo.value) lo = p;
      if (p.value >= s.prefLow && p.value <= s.prefHigh) inRange++;
    }
    final diff = last.value - first.value;
    final flat = s.unit == '%' ? 2.0 : 0.5;

    final IconData icon;
    final String head;
    if (pts.length < 2) {
      icon = Icons.timeline;
      head = 'Only one reading so far';
    } else if (diff.abs() < flat) {
      icon = Icons.trending_flat;
      head = '${s.name} stayed about the same';
    } else if (diff > 0) {
      icon = Icons.trending_up;
      head = '${s.name} is higher than at the first reading';
    } else {
      icon = Icons.trending_down;
      head = '${s.name} is lower than at the first reading';
    }

    final state = _avgState(s, avg);
    final good = state == 'within';
    final pct = (inRange * 100 / pts.length).round();

    return _tint(
      s.color,
      icon,
      head,
      [
        _body2(
          'The first reading was ${s.format(first.value)} around ${_when(first.time)}. '
          'The latest is ${s.format(last.value)} around ${_when(last.time)}.',
        ),
        _body2(
          'The average, ${s.format(avg)}, is $state the preferred range (${_prefText(s)}). '
          '$pct% of the readings were inside it.',
        ),
      ],
      badge: Align(
        alignment: Alignment.centerLeft,
        child: _pill(
          good ? 'Average in range' : (state == 'below' ? 'Average below range' : 'Average above range'),
          good ? Colors.green : Colors.red,
          good ? Icons.check_circle : Icons.warning_amber_rounded,
        ),
      ),
      details: [
        _detail('Highest', '${s.format(hi.value)} around ${_when(hi.time)}'),
        _detail('Lowest', '${s.format(lo.value)} around ${_when(lo.time)}'),
        _detail('Period', '${_stamp(d.from)} to ${_stamp(_range == 3 ? d.to : d.to.subtract(const Duration(minutes: 1)))}'),
        _detail(
          'How it is calculated',
          'Each point is a $_bucketText average of the sensor readings. ${st.count} readings were counted $_sinceText.',
        ),
        _detail('Water pump', _pumpLine(d)),
      ],
    );
  }

  // ── Description of the combined "All" graph ───────────────────────────────

  Widget _sensorLine(_Data d, _Sensor s) {
    final st = d.stats[s]!;
    final avg = st.avg;
    var badge = 'No data';
    var color = _muted;
    var text = 'No readings were saved $_sinceText.';
    if (avg != null) {
      final state = _avgState(s, avg);
      badge = state == 'within' ? 'In range' : (state == 'below' ? 'Below range' : 'Above range');
      color = state == 'within' ? Colors.green : Colors.red;
      text = 'Averaged ${s.format(avg)} (lowest ${s.format(st.min!)}, highest ${s.format(st.max!)}). '
          'Inside the preferred ${_prefText(s)} ${_inRangePct(d, s) ?? 0}% of the time.';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 4), child: _dot(s.color)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.name, style: TextStyle(fontWeight: FontWeight.bold, color: _text)),
                const SizedBox(height: 2),
                _small(text),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _pill(badge, color, null),
        ],
      ),
    );
  }

  Widget _allInsight(_Data d) => _card([
    _title('What this graph shows'),
    _small('A summary of $_rangeText'),
    const SizedBox(height: 6),
    for (final s in _sensors) _sensorLine(d, s),
    const Divider(height: 24),
    Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.water_drop, size: 18, color: _pump),
        const SizedBox(width: 8),
        Expanded(child: Text(_pumpLine(d), style: TextStyle(fontSize: 14, color: _text))),
      ],
    ),
    const SizedBox(height: 6),
    _hint(Icons.show_chart, 'Each point is a $_bucketText average. A broken line means no readings were saved for that time.'),
    _hint(Icons.compare_arrows, 'Each sensor has its own scale, so compare the shape (rising or falling), not the height of the lines.'),
    _hint(Icons.touch_app, 'Drag across the chart to read exact values. Tap a green band to see that pump run.'),
  ]);
  
  Widget _markerKey() => Container(
    width: double.infinity,
    padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('Actuator run markers', style: TextStyle(fontWeight: FontWeight.bold, color: _text)),
            const SizedBox(width: 14),
            Container(width: 5, height: 16, color: _pump),
            const SizedBox(width: 6),
            _small('Water pump'),
          ],
        ),
        _small('Shading shows when device was on. Tap marker for run details.'),
      ],
    ),
  );

  Widget _currentCard(List<_Sensor> shown) {
    return ValueListenableBuilder(
      valueListenable: LiveSensorService.sensorStatus,
      builder: (context, status, _) => ValueListenableBuilder(
        valueListenable: LiveSensorService.latestData,
        builder: (context, live, _) => _card([
          _title(shown.length == 1 ? 'Current Reading' : 'Current Readings'),
          const SizedBox(height: 10),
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
        ? 'In range'
        : v < s.prefLow
        ? 'Below range'
        : 'Above range';
    final stateColor = v == null ? _muted : (inRange ? Colors.green : Colors.red);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [_dot(s.color), Text(s.name, style: TextStyle(color: _text))]),
        _small(state, color: stateColor),
        _small(s.pref),
        const SizedBox(height: 4),
        Text(
          v == null ? '--' : s.format(v),
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: _text),
        ),
      ],
    );
  }


    // ── Observed change during runs ───────────────────────────────────────────

  // Average ON -> OFF for one reading row across all runs that have both.
  ({double onAvg, double offAvg, int n, int up, int down, int same})? _compare(_Data d, int i) {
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
    return (onAvg: sumOn / n, offAvg: sumOff / n, n: n, up: up, down: down, same: n - up - down);
  }

  Widget _deltaPill(double? d, String unit) {
    if (d == null) return _pill('No comparison', _muted, Icons.remove);
    if (d.abs() < _flat(unit)) return _pill('No real change', _muted, Icons.remove);
    return d > 0
        ? _pill('Rose ${d.toStringAsFixed(1)}$unit', _up, Icons.arrow_upward)
        : _pill('Dropped ${(-d).toStringAsFixed(1)}$unit', _pump, Icons.arrow_downward);
  }

  Widget _val(String label, double? v, String unit) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _small(label),
        Text(
          v == null ? '--' : formatSprinklerReading(v, unit),
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: _text),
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
              Expanded(child: Text(name, style: TextStyle(fontWeight: FontWeight.bold, color: _text))),
              if (c != null) _deltaPill(c.offAvg - c.onAvg, unit),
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
              'Compared in ${c.n} ${c.n == 1 ? 'run' : 'runs'}: lower after the pump in ${c.down}, '
              'higher in ${c.up}, about the same in ${c.same}.',
            ),
          ],
        ],
      ),
    );
  }

  Widget _changeCard(_Data d, List<int> rows) {
    final total = d.runs.fold<Duration>(Duration.zero, (a, r) => a + r.length);
    final compared = d.runs
        .where((r) => rows.any((i) => r.atOn.at(i) != null && r.atOff.at(i) != null))
        .length;
    return _card([
      Row(
        children: [
          _iconBadge(Icons.water_drop, _pump),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _title('Observed change during runs'),
                _small('Water pump · $_rangeText'),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 10),
      _small(
        'Each run saves the sensor readings when the pump turned ON and when it turned OFF '
        '(the same readings as Sprinkler Logs). Below are the averages of those readings.',
      ),
      const SizedBox(height: 12),
      if (d.runs.isEmpty)
        _tint(_muted, Icons.info_outline, 'No pump runs', [
          _body2('The water pump did not run $_sinceText.'),
        ])
      else ...[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _pill('${d.runs.length} ${d.runs.length == 1 ? 'run' : 'runs'}',
                _isDark ? _gold : _navy, Icons.repeat),
            _pill('Total ${formatSprinklerDuration(total)}', _pump, Icons.timer),
            _pill('$compared with ON/OFF readings', _muted, Icons.sensors),
          ],
        ),
        const SizedBox(height: 12),
        for (final i in rows) _changeRow(d, i),
        _small('Weather and other equipment can also affect these readings.'),
        _runList(d),
      ],
    ]);
  }

  // ── Recorded runs list ────────────────────────────────────────────────────

  Widget _runList(_Data d) {
    final latest = d.runs.reversed.take(20).toList();
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      shape: const Border(),
      collapsedShape: const Border(),
      title: Text('Recorded runs (${d.runs.length})',
          style: TextStyle(fontWeight: FontWeight.bold, color: _text)),
      subtitle: _small(d.runs.length > 20
          ? 'Showing the latest 20 · tap a run for details'
          : 'Tap a run for details'),
      children: [for (final run in latest) _runTile(run)],
    );
  }

  Widget _runTile(_Run run) {
    final until = run.ongoing
        ? 'now'
        : (run.end.day == run.start.day ? _hm(run.end) : _stamp(run.end));
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _showRun(run),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.grey.withValues(alpha: 0.25)),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Container(
              width: 4,
              height: 36,
              decoration: BoxDecoration(color: _pump, borderRadius: BorderRadius.circular(2)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_stamp(run.start),
                      style: TextStyle(fontWeight: FontWeight.bold, color: _text)),
                  _small('${run.mode} · until $until'),
                ],
              ),
            ),
            _pill(formatSprinklerDuration(run.length), _pump, Icons.timer),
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
              Expanded(child: Text(name, style: TextStyle(fontWeight: FontWeight.bold, color: _text))),
              _deltaPill(a == null || b == null ? null : b - a, unit),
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
        color: _isDark ? const Color(0xFF262626) : const Color(0xFFF4F7FB),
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
              Expanded(child: Text(label, style: TextStyle(fontWeight: FontWeight.bold, color: _text))),
              Text(time, style: TextStyle(fontWeight: FontWeight.w600, color: _text)),
            ],
          ),
          if (sample != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: _small('Historical sample at ${_hms(_farm(sample))}'),
            ),
          const Divider(height: 20),
          for (var i = 0; i < _readingRows.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Icon(_readingRows[i].$2, size: 18, color: _readingRows[i].$3),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_readingRows[i].$1, style: TextStyle(color: _text))),
                  Text(
                    r.at(i) == null ? '--' : formatSprinklerReading(r.at(i)!, _readingRows[i].$4),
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
              child: Text('Stop reason: $note', style: TextStyle(fontSize: 13, color: _text)),
            ),
        ],
      ),
    );
  }

  void _showRun(_Run run) {
    final on = _farm(run.start);
    final off = run.ongoing ? null : _farm(run.end);
    final status = run.ongoing ? 'Running now' : (run.completed ? 'Completed' : 'Not completed');
    final statusColor = run.ongoing ? _pump : (run.completed ? Colors.green : _muted);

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
                        Text('Water pump run',
                            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: _text)),
                        _small('${_md(on)}, ${on.year}'),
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
                  _pill(run.mode, _isDark ? _gold : _navy,
                      run.mode == 'Manual' ? Icons.touch_app : Icons.schedule),
                  _pill('Duration ${formatSprinklerDuration(run.length)}', _pump, Icons.timer),
                  _pill(status, statusColor, null),
                ],
              ),
              _sectionTitle('What changed during this run'),
              _small('Sensor readings when the pump turned ON compared with when it turned OFF.'),
              const SizedBox(height: 8),
              for (var i = 0; i < _readingRows.length; i++) _runChangeRow(run, i),
              if (run.ongoing) _small('The pump is still running, so there are no OFF readings yet.'),
              _sectionTitle('Timeline'),
              _readingCard(
                'Pump turned ON',
                Icons.play_circle,
                Colors.green,
                _hms(on),
                run.atOn,
              ),
              _readingCard(
                'Pump turned OFF',
                Icons.stop_circle,
                Colors.red,
                off == null ? 'Still running' : (off.day == on.day ? _hms(off) : _stampS(off)),
                run.atOff,
                note: run.stopReason,
              ),
              _small('Weather and other equipment can also affect these readings.'),
            ],
          ),
        ),
      ),
    );
  }

  void _showInfo(_Sensor s) => _dialog(
    '${s.name} trend',
    'The preferred range is ${s.prefLow.round()} – ${s.prefHigh.round()} ${s.unit}. '
        'Each point is an average of the readings in that period.',
  );

  void _dialog(String title, String body) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }
}

// ── Chart ────────────────────────────────────────────────────────────────────

const double _leftPad = 40, _rightPad = 8, _topPad = 6, _bottomPad = 20;

class _Chart extends StatefulWidget {
  final _Data data;
  final List<_Sensor> sensors;
  final double height;
  final void Function(_Run) onRunTap;

  const _Chart({
    required this.data,
    required this.sensors,
    required this.height,
    required this.onRunTap,
  });

  @override
  State<_Chart> createState() => _ChartState();
}

class _ChartState extends State<_Chart> {
  DateTime? _selected;

  DateTime _timeAt(double dx, double width) {
    final f = ((dx - _leftPad) / (width - _leftPad - _rightPad)).clamp(0.0, 1.0);
    final span = widget.data.to.difference(widget.data.from).inMilliseconds;
    return widget.data.from.add(Duration(milliseconds: (span * f).round()));
  }

  // Closest point to [t], or null when there is no data around that time.
  _Point? _near(_Sensor s, DateTime t) {
    _Point? best;
    var bestMs = widget.data.bucket.inMilliseconds;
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
    final t = _selected;
    var readout = '';
    if (t != null) {
      readout = [
        _stamp(t),
        for (final s in widget.sensors)
          '${s.name}: ${_near(s, t) == null ? '--' : s.format(_near(s, t)!.value)}',
      ].join('  ·  ');
    }

    return Column(
      children: [
        LayoutBuilder(
          builder: (context, c) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              final at = _timeAt(d.localPosition.dx, c.maxWidth);
              // A little slack so short runs are still easy to tap.
              final slack = widget.data.to.difference(widget.data.from) ~/ 80;
              for (final r in widget.data.runs) {
                if (at.isAfter(r.start.subtract(slack)) && at.isBefore(r.end.add(slack))) {
                  widget.onRunTap(r);
                  return;
                }
              }
              setState(() => _selected = at);
            },
            onHorizontalDragUpdate: (d) =>
                setState(() => _selected = _timeAt(d.localPosition.dx, c.maxWidth)),
            child: CustomPaint(
              size: Size(c.maxWidth, widget.height),
              painter: _ChartPainter(widget.data, widget.sensors, t, isDark),
            ),
          ),
        ),
        if (t != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              readout,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
      ],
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
        plot.left + plot.width * (t.difference(data.from).inMilliseconds / spanMs).clamp(0.0, 1.0);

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

    void label(String text, Offset at, {double align = 0}) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontSize: 9, color: isDark ? Colors.white60 : Colors.grey.shade600),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, at - Offset(tp.width * align, 0));
    }

    final single = sensors.length == 1;

    final runEdge = Paint()
      ..color = _pump
      ..strokeWidth = 1.5;
    for (final r in data.runs) {
      final left = x(r.start);
      final right = math.max(x(r.end), left + 2);
      // Shaded area = pump was ON.
      canvas.drawRect(
        Rect.fromLTRB(left, plot.top, right, plot.bottom),
        Paint()..color = _pump.withValues(alpha: 0.18),
      );
      // Solid line at the start time.
      canvas.drawLine(Offset(left, plot.top), Offset(left, plot.bottom), runEdge);
      // Solid line at the stop time (not drawn while the pump is still on).
      if (!r.ongoing) {
        canvas.drawLine(Offset(right, plot.top), Offset(right, plot.bottom), runEdge);
      }
    }

    final grid = Paint()
      ..color = Colors.grey.withValues(alpha: 0.25)
      ..strokeWidth = 1;
    final (lo, hi) = single ? axis(sensors.first) : (0.0, 100.0);
    final steps = single ? 5 : 2;
    for (var i = 0; i <= steps; i++) {
      final gy = plot.bottom - plot.height * i / steps;
      canvas.drawLine(Offset(plot.left, gy), Offset(plot.right, gy), grid);
      final v = (lo + (hi - lo) * i / steps).round();
      label(single ? '$v${sensors.first.unit}' : '$v', Offset(plot.left - 6, gy - 6), align: 1);
    }
    for (var i = 0; i <= 4; i++) {
      final gx = plot.left + plot.width * i / 4;
      canvas.drawLine(Offset(gx, plot.top), Offset(gx, plot.bottom), grid);
      final t = i == 4
          ? data.to.subtract(const Duration(minutes: 1))
          : data.from.add(Duration(milliseconds: spanMs * i ~/ 4));
      final text = data.to.difference(data.from).inHours <= 24 ? _hm(t) : _md(t);
      label(text, Offset(gx, plot.bottom + 5), align: i / 4);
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
        final gap = i == 0 ||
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
      canvas.drawLine(
        Offset(sx, plot.top),
        Offset(sx, plot.bottom),
        Paint()..color = isDark ? Colors.white54 : Colors.black45,
      );
    }
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.data != data || old.selected != selected || old.isDark != isDark;
}
// ── Custom range sheet ───────────────────────────────────────────────────────

class _AnalyticsRangeSheet extends StatefulWidget {
  final DateTime? initialStart;
  final DateTime? initialEnd;
  const _AnalyticsRangeSheet({this.initialStart, this.initialEnd});

  @override
  State<_AnalyticsRangeSheet> createState() => _AnalyticsRangeSheetState();
}

class _AnalyticsRangeSheetState extends State<_AnalyticsRangeSheet> {
  static const int _maxDays = 31;
  late DateTime _startDate, _endDate;
  late TimeOfDay _startTime, _endTime;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final start = _clamp(
      widget.initialStart ?? now.subtract(const Duration(hours: 24)),
      now,
    );
    final end = _clamp(widget.initialEnd ?? now, now);
    _startDate = start;
    _startTime = TimeOfDay.fromDateTime(start);
    _endDate = end;
    _endTime = TimeOfDay.fromDateTime(end);
  }

  DateTime get _fullStart => DateTime(
    _startDate.year, _startDate.month, _startDate.day,
    _startTime.hour, _startTime.minute,
  );
  DateTime get _fullEnd => DateTime(
    _endDate.year, _endDate.month, _endDate.day,
    _endTime.hour, _endTime.minute,
  );

  DateTime _firstAllowed(DateTime now) =>
      DateTime(now.year, now.month, now.day - _maxDays);

  DateTime _clamp(DateTime v, DateTime now) {
    final first = _firstAllowed(now);
    if (v.isBefore(first)) return first;
    return v.isAfter(now) ? now : v;
  }

  // The end can never be in the future.
  DateTime get _effectiveEnd {
    final now = DateTime.now();
    return _fullEnd.isAfter(now) ? now : _fullEnd;
  }

  String? get _error {
    final now = DateTime.now();
    final first = _firstAllowed(now);
    if (_fullStart.isBefore(first) || _fullEnd.isBefore(first)) {
      return 'Choose dates within the past $_maxDays days.';
    }
    if (_fullStart.isAfter(now)) return 'Start time cannot be in the future.';
    if (!_effectiveEnd.isAfter(_fullStart)) return 'End must be after the start.';
    if (_effectiveEnd.difference(_fullStart) < const Duration(hours: 1)) {
      return 'Choose a range of at least 1 hour.';
    }
    return null;
  }

  Future<void> _pickDate(bool isStart) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _clamp(isStart ? _startDate : _endDate, now),
      firstDate: _firstAllowed(now),
      lastDate: now,
    );
    if (picked == null || !mounted) return;
    setState(() => isStart ? _startDate = picked : _endDate = picked);
  }

  Future<void> _pickTime(bool isStart) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: isStart ? _startTime : _endTime,
      initialEntryMode: TimePickerEntryMode.dial,
    );
    if (picked == null || !mounted) return;
    setState(() => isStart ? _startTime = picked : _endTime = picked);
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF1E1E1E) : Colors.white;
    final text = dark ? Colors.white : _navy;
    final muted = dark ? Colors.white60 : Colors.grey.shade600;
    final accent = dark ? _gold : _navy;
    final error = _error;

    Widget chip(IconData icon, String label, VoidCallback onTap) => Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: accent.withValues(alpha: 0.3)),
          ),
          child: Row(
            children: [
              Icon(icon, size: 16, color: accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: text,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    Widget label(String t) => Text(
      t,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: muted,
        letterSpacing: 0.5,
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        left: 24,
        right: 24,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom +
            MediaQuery.of(context).padding.bottom +
            24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Icon(Icons.date_range, color: accent, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Custom Date Range',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: text,
                  ),
                ),
              ),
              GestureDetector(
                onTap: () => Navigator.pop(context),
                child: Icon(Icons.close, color: muted, size: 22),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Select dates within the past $_maxDays days (at least 1 hour).',
            style: TextStyle(fontSize: 12, color: muted),
          ),
          const SizedBox(height: 20),
          label('From'),
          const SizedBox(height: 8),
          Row(
            children: [
              chip(Icons.calendar_today_outlined,
                  '${_md(_startDate)}, ${_startDate.year}', () => _pickDate(true)),
              const SizedBox(width: 8),
              chip(Icons.access_time, _startTime.format(context),
                  () => _pickTime(true)),
            ],
          ),
          const SizedBox(height: 16),
          label('To'),
          const SizedBox(height: 8),
          Row(
            children: [
              chip(Icons.calendar_today_outlined,
                  '${_md(_endDate)}, ${_endDate.year}', () => _pickDate(false)),
              const SizedBox(width: 8),
              chip(Icons.access_time, _endTime.format(context),
                  () => _pickTime(false)),
            ],
          ),
          if (error != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const Icon(Icons.error_outline, size: 14, color: Colors.red),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    error,
                    style: const TextStyle(color: Colors.red, fontSize: 12),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton(
              onPressed: error != null
                  ? null
                  : () => Navigator.pop(
                      context,
                      DateTimeRange(start: _fullStart, end: _effectiveEnd),
                    ),
              style: ElevatedButton.styleFrom(
                backgroundColor: _navy,
                foregroundColor: _gold,
                disabledBackgroundColor: Colors.grey.shade300,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text(
                'Apply Range',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
            ),
          ),
        ],
      ),
    );
  }
}