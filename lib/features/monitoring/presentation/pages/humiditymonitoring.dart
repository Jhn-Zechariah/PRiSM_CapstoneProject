import 'package:prism_app/core/services/account_cache_policy.dart';
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart' show DateFormat;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';
import 'package:prism_app/core/widgets/app_top_bar.dart';
import 'package:prism_app/core/widgets/snackbar.dart';
import '../../../../core/widgets/build_tab_bar.dart';
import 'package:prism_app/features/dashboard/presentation/pages/Dashboard_Screen.dart';
import 'package:prism_app/features/monitoring/data/today_readings_store.dart';
import 'package:prism_app/features/monitoring/data/sensor_database.dart';
import 'package:prism_app/features/monitoring/data/monitoring_history_store.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_confirmation.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_control_card.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_controller.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_thresholds.dart';

// Display order shared with the Temperature screen and Analytics. The internal
// range index stays legacy (0 = 30 days, 1 = 7 days, 2 = Today, 3 = Custom);
// [_kHumidityRangeOrder] maps the visible tab position to that index.
const List<String> kHumidityTimeRanges = [
  'Today',
  '7 days',
  '30 days',
  'Custom',
];
const List<int> _kHumidityRangeOrder = [2, 1, 0, 3];
const int _kHumHourlyMinSpanHours =
    6; // ranges this long or longer use sensor_readings_hourly

// The air temperature line uses a right-hand axis of 0 to this many °C.
const double _kHumAmbientAxisMax = 50;

// Graph line colors: humidity is teal, air temperature is orange.
Color _humLineColor(bool isDark) =>
    isDark ? const Color(0xFF4DB6AC) : const Color(0xFF00897B);
Color _ambientLineColor(bool isDark) =>
    isDark ? const Color(0xFFFF8A50) : const Color(0xFFE8622A);

String _humFormatDateTime(DateTime dt) =>
    DateFormat('MMM d, yyyy h:mm a').format(dt);

String _humFormatDate(DateTime d) => DateFormat('MMM d, yyyy').format(d);

String _humFormatTime(TimeOfDay t) {
  final h = t.hour == 0
      ? 12
      : t.hour > 12
      ? t.hour - 12
      : t.hour;
  final min = t.minute.toString().padLeft(2, '0');
  final p = t.period == DayPeriod.am ? 'AM' : 'PM';
  return '${h.toString().padLeft(2, '0')}:$min $p';
}

DateTimeRange? _humResolveTimeRange(
  int index,
  DateTime? customStart,
  DateTime? customEnd,
) {
  final now = DateTime.now();
  switch (index) {
    case 0:
      return DateTimeRange(
        start: DateTime(now.year, now.month, 1),
        end: now, // never the end of the month
      );
    case 1:
      final ws = now.subtract(Duration(days: now.weekday - 1));
      return DateTimeRange(
        start: DateTime(ws.year, ws.month, ws.day), // Monday 12:00 AM
        end: now, // never Sunday
      );
    case 2:
      return DateTimeRange(
        start: DateTime(now.year, now.month, now.day),
        end: now,
      );
    case 3:
      if (customStart == null || customEnd == null) return null;
      return DateTimeRange(start: customStart, end: customEnd);
    default:
      return null;
  }
}

// Chart gap handling: a gap is a stretch with no readings (connection lost).
const double _kHumGapHours = 15 / 3600.0; // > 15s without data = gap
const double _kHumBlankHours = 20 / 3600.0; // gap is drawn this wide (60 px)
const int _kHumTail = 360; // same as rawTailCount on the Today chart

class _HumGap {
  final double start;
  final double end;
  const _HumGap(this.start, this.end);
}

List<_HumGap> _humFindGaps(
  List<Map<String, double>> data, {
  required double gap,
  required int tailStart,
}) {
  final gaps = <_HumGap>[];
  // Older data is stored thinned (one point per 30s), so it needs a looser limit.
  final oldGap = gap > 45 / 3600.0 ? gap : 45 / 3600.0;
  for (int i = 1; i < data.length; i++) {
    final limit = i >= tailStart ? gap : oldGap;
    final a = data[i - 1]['x']!;
    final b = data[i]['x']!;
    if (b - a > limit) gaps.add(_HumGap(a, b));
  }
  return gaps;
}

// Converts a real time (hours) to a chart position (hours) where every gap
// longer than [blank] is squeezed down to [blank].
double _humCompressX(double h, List<_HumGap> gaps, double blank) {
  double shift = 0;
  for (final g in gaps) {
    final len = g.end - g.start;
    if (len <= blank) continue;
    if (h >= g.end) {
      shift += len - blank;
    } else if (h > g.start) {
      return g.start - shift + blank * ((h - g.start) / len);
    } else {
      break;
    }
  }
  return h - shift;
}

// Fit-to-screen layout (Week / Month / Custom of 6 h or more).
const double _kHumFitLeftPad = 52;
const double _kHumFitBottomPad = 60;

const List<String> _kHumDayNames = [
  'Mon',
  'Tue',
  'Wed',
  'Thu',
  'Fri',
  'Sat',
  'Sun',
];
const List<String> _kHumMonthNames = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String _humClock(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
}

// "3:00 PM – 4:00 PM" for the hour that contains [t].
String _humHourRangeLabel(DateTime t) {
  final s = DateTime(t.year, t.month, t.day, t.hour);
  return '${_humClock(s)} – ${_humClock(s.add(const Duration(hours: 1)))}';
}

class HumidityMonitoring extends StatefulWidget {
  final VoidCallback? onSwitchToTemperature;
  final ValueChanged<double>? onMaxHumidityChanged;
  final SprinklerController? sprinklerController;

  /// When true the screen is hosted inside the Monitoring hub, which owns the
  /// top bar and the Temperature/Humidity switch.
  final bool embeddedInHub;

  const HumidityMonitoring({
    super.key,
    this.onSwitchToTemperature,
    this.onMaxHumidityChanged,
    this.sprinklerController,
    this.embeddedInHub = false,
  });

  @override
  State<HumidityMonitoring> createState() => _HumidityMonitoringState();
}

class _HumidityMonitoringState extends State<HumidityMonitoring>
    with WidgetsBindingObserver {
  int _selectedTab = 1;
  int _selectedTimeRange = 2;
  int _selectedHistorySection = 0; // 0 = air humidity, 1 = air temperature
  DateTime? _lastUpdated;
  bool _isSprinklerLoading = false;

  late bool _isLoading;

  String _connectionStatus = LiveSensorService.connectionStatus.value;
  String _sensorStatus = LiveSensorService.sensorStatus.value;

  Timer? _durationTimer;
  DateTime? _sprinklerActivatedAt;

  double? _currentHumidity;
  double? _currentAmbient;

  // static: keeps today's collected data across navigating away from and
  // back to this screen. These used to be per-instance fields, so leaving
  // and returning threw away everything collected so far and started
  // over empty, waiting on a fresh Firestore fetch — visible as the graph
  // and Review card resetting to just the newest live reading.
  static final List<Map<String, double>> _minuteBufferToday = [];
  static String _minuteBufferDayKey = '';

  // Tracks whether the full-day Firestore history fetch has completed for
  // today, SEPARATELY from _minuteBufferDayKey (which just tracks "which
  // day does the buffer currently belong to" for clear-on-rollover). Using
  // the same variable for both used to let a live point that arrived
  // before the history fetch resolved stamp the day key early, which made
  // the fetch's own "already loaded" guard bail out and silently discard
  // the whole day's history.
  static String _todayHistoryFetchedDayKey = '';

  // Exact running stats for Today (independent of chart sampling).
  static double? _statMax;
  static double? _statMin;
  static double _statSum = 0;
  static int _statCount = 0;
  // Exact running stats for Today's air temperature (DHT22 ambientTemp).
  static double? _aStatMax;
  static double? _aStatMin;
  static double _aStatSum = 0;
  static int _aStatCount = 0;
  static DateTime _lastPersist = DateTime.fromMillisecondsSinceEpoch(0);
  static const String _prefsKey =
      'hum_today_v3'; // v2 had no air temperature, ignore it
  static DateTime? _lastDocTs; // timestamp of the last document counted
  static bool _syncing = false;
  static bool _fullSyncRunning = false;

  static String? _cacheOwner;
  static void prepareCache() {
    final uid = AccountCachePolicy.currentUid;
    if (_cacheOwner == uid && AccountCachePolicy.canUseCache) return;
    _cacheOwner = uid;
    _minuteBufferToday.clear();
    _rangeCache.clear();
    _minuteBufferDayKey = '';
    _todayHistoryFetchedDayKey = '';
    _lastDocTs = null;
    _lastPersist = DateTime.fromMillisecondsSinceEpoch(0);
    _resetStats();
  }

  static void _resetStats() {
    _statMax = null;
    _statMin = null;
    _statSum = 0;
    _statCount = 0;
    _aStatMax = null;
    _aStatMin = null;
    _aStatSum = 0;
    _aStatCount = 0;
  }

  static void _addToAmbientStats(double a) {
    if (_aStatMax == null || a > _aStatMax!) _aStatMax = a;
    if (_aStatMin == null || a < _aStatMin!) _aStatMin = a;
    _aStatSum += a;
    _aStatCount++;
    _raiseSharedAirMax(a);
  }

  // Air temperature from a reading, or null when it is missing or invalid.
  static double? _ambientOf(Map data) {
    if (data['ambientTempValid'] == false) return null;
    final a = (data['ambientTemp'] as num?)?.toDouble();
    if (a == null || !a.isFinite || a <= -40 || a >= 80) return null;
    return a;
  }

  static void _addToStats(double h) {
    if (_statMax == null || h > _statMax!) _statMax = h;
    if (_statMin == null || h < _statMin!) _statMin = h;
    _statSum += h;
    _statCount++;
    _raiseSharedMax(h);
  }

  // Every reading this screen counts also raises the shared max that the
  // Dashboard shows, right away (not only after a Firestore sync succeeds),
  // so both always display the same "highest today".
  static void _raiseSharedMax(double h) {
    SensorMemory.resetIfNewDay();
    if (h > SensorMemory.lastHumidityMaxToday) {
      SensorMemory.lastHumidityMaxDate = SensorMemory.todayKey();
      SensorMemory.setHumidityMaxToday(h);
      SensorMemory.save();
    }
  }

  // Same idea as _raiseSharedMax, for the air temperature the Dashboard shows.
  static void _raiseSharedAirMax(double a) {
    SensorMemory.resetIfNewDay();
    if (a > SensorMemory.lastAirTempMaxToday) {
      SensorMemory.lastAirTempMaxDate = SensorMemory.todayKey();
      SensorMemory.setAirTempMaxToday(a);
      SensorMemory.save();
    }
  }

  static Future<void> _persistToday() async {
    if (!AccountCachePolicy.canUseCache) return;
    try {
      final out = <List<double>>[];
      double lastX = -1;
      // Keep the last hour at full resolution (every 10s reading) so the
      // dotted part of the graph is complete after a restart. Older data
      // is thinned to one point per 30s.
      final fullResFrom = _minuteBufferToday.isEmpty
          ? 0.0
          : _minuteBufferToday.last['x']! - 1.0;
      // [x, humidity] or [x, humidity, airTemp]
      List<double> row(Map<String, double> p) => [
        p['x']!,
        p['humidity']!,
        if (p['ambient'] != null) p['ambient']!,
      ];
      for (final p in _minuteBufferToday) {
        final x = p['x']!;
        if (x >= fullResFrom || lastX < 0 || x - lastX >= 30 / 3600.0) {
          out.add(row(p));
          lastX = x;
        }
      }
      if (_minuteBufferToday.isNotEmpty &&
          _minuteBufferToday.last['x'] != lastX) {
        out.add(row(_minuteBufferToday.last));
      }
      // Build the payload BEFORE any await so stats and lastTs always match.
      final payload = jsonEncode({
        'day': _minuteBufferDayKey,
        'pts': out,
        'max': _statMax,
        'min': _statMin,
        'sum': _statSum,
        'count': _statCount,
        'aMax': _aStatMax,
        'aMin': _aStatMin,
        'aSum': _aStatSum,
        'aCount': _aStatCount,
        'lastTs': _lastDocTs?.millisecondsSinceEpoch,
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '${_prefsKey}_${AccountCachePolicy.designatedUid}',
        payload,
      );
    } catch (e) {
      debugPrint('[Hum persist] failed: $e');
    }
  }

  static Future<bool> _restoreToday() async {
    if (!AccountCachePolicy.canUseCache) return false;
    if (_minuteBufferToday.isNotEmpty || _syncing) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(
        '${_prefsKey}_${AccountCachePolicy.designatedUid}',
      );
      if (raw == null) return false;
      final m = jsonDecode(raw) as Map<String, dynamic>;
      if (m['day'] != SensorMemory.todayKey()) return false;
      final lastTs = (m['lastTs'] as num?)?.toInt();
      if (lastTs == null) return false;
      if (_minuteBufferToday.isNotEmpty || _syncing) return false;
      for (final p in (m['pts'] as List)) {
        _minuteBufferToday.add({
          'x': (p[0] as num).toDouble(),
          'humidity': (p[1] as num).toDouble(),
          if ((p as List).length > 2) 'ambient': (p[2] as num).toDouble(),
        });
      }
      _statMax = (m['max'] as num?)?.toDouble();
      _statMin = (m['min'] as num?)?.toDouble();
      _statSum = (m['sum'] as num?)?.toDouble() ?? 0;
      _statCount = (m['count'] as num?)?.toInt() ?? 0;
      _aStatMax = (m['aMax'] as num?)?.toDouble();
      _aStatMin = (m['aMin'] as num?)?.toDouble();
      _aStatSum = (m['aSum'] as num?)?.toDouble() ?? 0;
      _aStatCount = (m['aCount'] as num?)?.toInt() ?? 0;
      _lastDocTs = DateTime.fromMillisecondsSinceEpoch(lastTs);
      _minuteBufferDayKey = m['day'] as String;
      if (_statMax != null) _raiseSharedMax(_statMax!);
      if (_aStatMax != null) _raiseSharedAirMax(_aStatMax!);
      return true;
    } catch (e) {
      debugPrint('[Hum restore] failed: $e');
      return false;
    }
  }

  // Minute-level data for the Custom range tab — kept separate from
  // _minuteBufferToday since it covers an arbitrary user-picked range
  // instead of "today", and isn't fed by live readings.
  final List<Map<String, double>> _minuteBufferCustom = [];
  String _minuteCustomRangeKey = '';
  bool _minuteCustomLoading = false;
  bool _rangeLoadFailed = false;
  bool _rangeHasGaps = false;
  int _rangeRequestId = 0;

  // Keeps the loaded Week/Month so re-tapping a tab costs no Firestore reads.
  static final Map<int, Map<String, dynamic>> _rangeCache = {};

  // Start of the range that _minuteBufferCustom was loaded for. Used to
  // ignore stale data when a new week/month begins.
  DateTime? _minuteBufferRangeStart;

  static const double _kChartLeftPad = 36;
  static const double _kChartRightPad = 8;

  // Today's graph ends at the current time (hours since 12:00 AM).
  double _todayEndHours() {
    final now = DateTime.now();
    final midnight = DateTime(now.year, now.month, now.day);
    double end = now.difference(midnight).inMilliseconds / 3600000.0;
    final data = _activeChartData;
    // Tolerate small clock differences between phone and ESP32.
    if (data.isNotEmpty && data.last['x']! > end) end = data.last['x']!;
    return end;
  }

  // Canvas is only as wide as 12:00 AM -> now (after gap compression).
  double _todayCanvasWidth(double endMapped) {
    final w =
        _kChartLeftPad + _kChartRightPad + endMapped * _todayChartPxPerHour;
    final minW = MediaQuery.of(context).size.width - 56;
    return w < minW ? minW : w;
  }

  // Pixel position of the newest reading on Today's canvas.
  double _todayLatestPx() {
    final data = _activeChartData;
    final endHours = _todayEndHours();
    final tailStart = (data.length - _kHumTail).clamp(0, data.length);
    final gaps = _humFindGaps(data, gap: _kHumGapHours, tailStart: tailStart);
    final endMapped = _humCompressX(endHours, gaps, _kHumBlankHours);
    final latestX = data.isNotEmpty ? data.last['x']! : endHours;
    final latestMapped = _humCompressX(latestX, gaps, _kHumBlankHours);
    final chartWidth =
        _todayCanvasWidth(endMapped) - _kChartLeftPad - _kChartRightPad;
    final frac = endMapped > 0 ? latestMapped / endMapped : 1.0;
    return _kChartLeftPad + frac * chartWidth;
  }

  // Statistics combine available hourly sums/counts/extremes and raw partial
  // hours. Missing completed-hour summaries are disclosed below the graph.
  double? _rangeStatMax;
  double? _rangeStatMin;
  double _rangeStatSum = 0;
  int _rangeStatCount = 0;
  // Same for the air temperature.
  double? _rangeAStatMax;
  double? _rangeAStatMin;
  double _rangeAStatSum = 0;
  int _rangeAStatCount = 0;

  void _resetRangeStats() {
    _rangeStatMax = null;
    _rangeStatMin = null;
    _rangeStatSum = 0;
    _rangeStatCount = 0;
    _rangeAStatMax = null;
    _rangeAStatMin = null;
    _rangeAStatSum = 0;
    _rangeAStatCount = 0;
  }

  static bool _humidityCacheIsToday() =>
      AccountCachePolicy.canUseCache &&
      SensorMemory.lastHumidityChartDate == SensorMemory.todayKey();

  // True when today's readings are already in memory (or restored from
  // local storage), so the graph can be shown immediately.
  static bool _todayBufferReady() =>
      _minuteBufferToday.isNotEmpty &&
      _minuteBufferDayKey == SensorMemory.todayKey();

  late final List<Map<String, double>> _chartData;

  List<Map<String, double>> get _activeChartData {
    // Today uses the live/full-day minute buffer plus live points that
    // Firestore has not delivered yet.
    if (_selectedTimeRange == 2) {
      final now = DateTime.now();
      final midnightMs = DateTime(
        now.year,
        now.month,
        now.day,
      ).millisecondsSinceEpoch;
      // After midnight, hide yesterday's points until the next sync clears them.
      final isStale =
          _minuteBufferDayKey.isNotEmpty &&
          _minuteBufferDayKey != SensorMemory.todayKey();
      final base = isStale ? <Map<String, double>>[] : _minuteBufferToday;
      final live = _livePoints.where((p) => p['ts']! >= midnightMs).toList();
      if (live.isEmpty) return base;
      final lastX = base.isEmpty ? -1.0 : base.last['x']!;
      final extra = live.where((p) => p['x']! > lastX).toList()
        ..sort((a, b) => a['x']!.compareTo(b['x']!));
      if (extra.isEmpty) return base;
      return [...base, ...extra];
    }

    // This Month, This Week, and Custom use their loaded range buffer.
    // Ignore data loaded for a previous range (e.g. last week) until the
    // new range has been fetched.
    final r = _humResolveTimeRange(
      _selectedTimeRange,
      _customStart,
      _customEnd,
    );
    if (r != null &&
        _minuteBufferRangeStart != null &&
        r.start != _minuteBufferRangeStart) {
      return <Map<String, double>>[];
    }
    return _minuteBufferCustom;
  }

  DateTime? _customStart;
  DateTime? _customEnd;
  bool _zoomHumidity = false; // false = 0–100 %, true = 40–100 %
  bool _fitTodayToDay = false;
  bool _zoomAmbient = false; // false = 0–50 °C, true = 10–40 °C
  bool _hasScrolledTempToNow = false;
  double? _holdX; // hours from range start of the held point
  double? _holdValue; // reading of the held hour
  bool _holdAmbient = false; // which graph is being held
  Timer? _hourlyRefreshTimer;
  Timer? _todaySyncTimer;

  // Today's chart is drawn on a wide canvas so every 10-second reading
  // gets its own dot. 10800 px/hour = 30 px between readings.
  static const double _todayChartPxPerHour = 10800;
  final ScrollController _todayChartScrollController = ScrollController();
  final ScrollController _customChartScrollController = ScrollController();
  // The air temperature graph has its own scroll views, kept at the same
  // position as the humidity graph's.
  final ScrollController _todayTempScrollController = ScrollController();
  final ScrollController _customTempScrollController = ScrollController();
  bool _hasScrolledChartToNow = false;

  // Scrolling either graph scrolls the other one to the same place.
  void _linkScroll(ScrollController a, ScrollController b) {
    void follow(ScrollController from, ScrollController to) {
      if (!from.hasClients || !to.hasClients) return;
      final target = from.offset.clamp(0.0, to.position.maxScrollExtent);
      if ((to.offset - target).abs() > 0.5) to.jumpTo(target);
    }

    a.addListener(() => follow(a, b));
    b.addListener(() => follow(b, a));
  }

  @override
  void initState() {
    super.initState();
    SensorMemory.prepareCache();
    prepareCache();
    _chartData = _humidityCacheIsToday()
        ? List.of(SensorMemory.lastHumidityChartData)
        : [];
    _isLoading = !_todayBufferReady() && !_humidityCacheIsToday();
    _connectionStatus = LiveSensorService.connectionStatus.value;
    _sensorStatus = LiveSensorService.sensorStatus.value;
    LiveSensorService.start();
    WidgetsBinding.instance.addObserver(this);
    _linkScroll(_todayChartScrollController, _todayTempScrollController);
    _linkScroll(_customChartScrollController, _customTempScrollController);
    _seedLivePointFromLatest(); // show the newest reading right away
    _initData();
    _loadSprinklerState();
    humidityMaxTodayNotifier.addListener(_onHumidityMaxNotifierChanged);
    LiveSensorService.latestData.addListener(_onLiveDataChanged);
    LiveSensorService.connectionStatus.addListener(_onSharedStatusChanged);
    LiveSensorService.sensorStatus.addListener(_onSharedStatusChanged);
    // Pull new humidity_second readings into Today's graph every 10s,
    // matching the ESP32's 10s save interval. Incremental only — a full
    // re-read of today's history would cost 360 reads per elapsed hour.
    _todaySyncTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!mounted || !_wasTickerEnabled) return;

      if (_selectedTimeRange == 2) {
        unawaited(_syncToday());
      }
    });
    // Every minute: Week/Month check whether a new week/month started or
    // the hourly refresh is due. The range key makes this a no-op otherwise.
    _hourlyRefreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted || _minuteCustomLoading || !_wasTickerEnabled) return;
      if (_selectedTimeRange == 0 || _selectedTimeRange == 1) {
        _loadMinuteChartForRange(_selectedTimeRange);
      }
    });
  }

  // Live readings straight from LiveSensorService (every ~10s). Drawn after
  // the Firestore history and dropped once Firestore has caught up.
  // static: live points survive leaving and re-entering this screen.
  static final List<Map<String, double>> _livePoints = [];

  // Adds the newest live reading to the graph right away (when the screen
  // opens or the app comes back), instead of waiting for the next sensor
  // update.
  void _seedLivePointFromLatest() {
    if (LiveSensorService.sensorStatus.value == "Sensor Offline") return;
    final data = LiveSensorService.latestData.value;
    if (data == null) return;
    _currentAmbient = _ambientOf(data);
    if ((data['ambientHumidityValid'] as bool? ?? true) == false) return;
    final h = (data['ambientHumidity'] as num?)?.toDouble();
    if (h == null || h <= 0 || h > 100) return;
    _currentHumidity = h;
    _addLivePoint(h, data);
  }

  // When the app comes back from the background while this screen is open,
  // jump straight to the latest reading and pull in the missed readings.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    if (_selectedTimeRange != 2) return;
    _seedLivePointFromLatest();
    setState(() {});
    _scrollToNowSoon();
    unawaited(
      _syncToday().then((_) {
        if (mounted && _selectedTimeRange == 2) _scrollToNowSoon();
      }),
    );
  }

  bool _wasTickerEnabled = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled && !_wasTickerEnabled) {
      // Screen is visible again after navigating away. Keep the user's
      // selected range (state preservation) and only sync Today's data when
      // Today is the active view.
      if (_selectedTimeRange == 2) {
        _seedLivePointFromLatest();
        _scrollToNowSoon();
        unawaited(
          _syncToday().then((_) {
            if (mounted && _selectedTimeRange == 2) _scrollToNowSoon();
          }),
        );
      }
    }
    _wasTickerEnabled = enabled;
  }

  void _addLivePoint(double humidity, Map? data) {
    // Prefer the sensor's own timestamp so the dot lands on the same
    // 10-second slot as its Firestore document. Falls back to phone time.
    DateTime? ts;
    final rawTs = data?['timestamp'];
    if (rawTs is Timestamp) {
      ts = rawTs.toDate();
    } else if (rawTs is String) {
      ts = DateTime.tryParse(rawTs)?.toLocal();
    }
    ts ??= DateTime.now();

    final now = DateTime.now();
    final todayMidnight = DateTime(now.year, now.month, now.day);

    // Drop anything from a previous day.
    _livePoints.removeWhere(
      (p) => p['ts']! < todayMidnight.millisecondsSinceEpoch,
    );
    if (ts.isBefore(todayMidnight)) return;

    // Snap to the 10-second grid (:00, :10, :20 ...).
    final slotSec = (ts.difference(todayMidnight).inSeconds ~/ 10) * 10;
    final slotTime = todayMidnight.add(Duration(seconds: slotSec));
    final slotMs = slotTime.millisecondsSinceEpoch.toDouble();

    // One dot per slot: repeated notifications for the same reading
    // are ignored.
    if (_livePoints.any((p) => p['ts'] == slotMs)) return;

    final ambient = data == null ? null : _ambientOf(data);
    _livePoints.add({
      'x': slotSec / 3600.0,
      'humidity': humidity,
      'ambient': ?ambient,
      'ts': slotMs,
    });
  }

  // Keeps the newest dot in view, but only if the user is already looking
  // near it (so it doesn't yank the view while browsing older data).
  void _followLiveIfNear() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _selectedHistorySection == 1
          ? _todayTempScrollController
          : _todayChartScrollController;
      if (!mounted || !c.hasClients || _selectedTimeRange != 2) return;

      final data = _activeChartData;
      if (data.isEmpty) return;
      final nowX = _todayLatestPx();
      final viewport = c.position.viewportDimension;

      if (nowX > c.offset + viewport * 0.85 &&
          nowX < c.offset + viewport + 200) {
        final target = (nowX - viewport * 0.6).clamp(
          0.0,
          c.position.maxScrollExtent,
        );
        c.animateTo(
          target,
          duration: const Duration(milliseconds: 500),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _onSharedStatusChanged() {
    if (!mounted) return;

    final newConnectionStatus = LiveSensorService.connectionStatus.value;

    final newSensorStatus = LiveSensorService.sensorStatus.value;

    setState(() {
      _connectionStatus = newConnectionStatus;
      _sensorStatus = newSensorStatus;

      // Never display an old humidity value when
      // the sensor is offline or the app has no connection.
      if (_sensorStatus == "Sensor Offline" ||
          _connectionStatus == "No Connection") {
        _currentHumidity = null;
        _currentAmbient = null;
      }
    });
  }

  // Loads today's persisted per-minute readings from the ESP32's
  // humidity_minute collection so the Minute view has real history
  // instead of only whatever arrived live while this screen happened to
  // be open. Runs once per day (guarded by _minuteBufferDayKey) — after
  // that, _appendMinuteBufferPoint keeps it current as live data arrives.

  // Historical ranges use shared hourly summaries for spans of six hours
  // or more, and raw readings for shorter spans and partial boundary hours.
  Future<void> _loadMinuteChartForRange(int rangeIndex) async {
    final range = _humResolveTimeRange(rangeIndex, _customStart, _customEnd);

    if (range == null) return;

    final start = range.start;
    final now = DateTime.now();

    final end = range.end.isAfter(now) ? now : range.end;

    final rangeKey = rangeIndex == 3
        ? '$rangeIndex-${start.millisecondsSinceEpoch}-${end.millisecondsSinceEpoch}'
        : '$rangeIndex-${start.millisecondsSinceEpoch}-${SensorMemory.todayKey()}-${DateTime.now().hour}-${end.difference(start).inHours < _kHumHourlyMinSpanHours ? DateTime.now().minute ~/ 15 : 0}';

    if (_minuteCustomRangeKey == rangeKey) {
      return;
    }

    // Already loaded this hour: restore from memory, no Firestore reads.
    final cached = _rangeCache[rangeIndex];
    if (AccountCachePolicy.canUseCache &&
        cached != null &&
        cached['key'] == rangeKey) {
      if (!mounted) return;
      setState(() {
        _minuteBufferCustom
          ..clear()
          ..addAll(List<Map<String, double>>.from(cached['points'] as List));
        _minuteCustomRangeKey = rangeKey;
        _minuteBufferRangeStart = start;
        _rangeStatMax = cached['max'] as double?;
        _rangeStatMin = cached['min'] as double?;
        _rangeStatSum = cached['sum'] as double;
        _rangeStatCount = cached['count'] as int;
        _rangeHasGaps = cached['hasGaps'] as bool? ?? false;
        _rangeAStatMax = cached['aMax'] as double?;
        _rangeAStatMin = cached['aMin'] as double?;
        _rangeAStatSum = cached['aSum'] as double;
        _rangeAStatCount = cached['aCount'] as int;
        _minuteCustomLoading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_customChartScrollController.hasClients) {
          _customChartScrollController.jumpTo(
            _customChartScrollController.position.maxScrollExtent,
          );
        }
      });
      return;
    }

    if (mounted) {
      setState(() {
        _minuteCustomLoading = true;
      });
    }

    final requestId = ++_rangeRequestId;
    _rangeLoadFailed = false;
    _rangeHasGaps = false;

    try {
      final points = await _fetchCompleteHumRange(start, end, requestId);

      if (!mounted ||
          requestId != _rangeRequestId ||
          _selectedTimeRange != rangeIndex) {
        return;
      }

      if (rangeIndex == 3 &&
          (_customStart != start || _customEnd != range.end)) {
        return;
      }

      setState(() {
        _minuteBufferCustom
          ..clear()
          ..addAll(points);

        _minuteCustomRangeKey = rangeKey;
        _minuteBufferRangeStart = start;
        _rangeCache[rangeIndex] = {
          'key': rangeKey,
          'points': List<Map<String, double>>.from(points),
          'max': _rangeStatMax,
          'min': _rangeStatMin,
          'sum': _rangeStatSum,
          'count': _rangeStatCount,
          'hasGaps': _rangeHasGaps,
          'aMax': _rangeAStatMax,
          'aMin': _rangeAStatMin,
          'aSum': _rangeAStatSum,
          'aCount': _rangeAStatCount,
        };
      });

      if (rangeIndex != 3) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_customChartScrollController.hasClients) {
            return;
          }

          _customChartScrollController.jumpTo(
            _customChartScrollController.position.maxScrollExtent,
          );
        });
      }
    } catch (e) {
      debugPrint('[MinuteChart/humidity range] query failed: $e');
      if (requestId == _rangeRequestId) _rangeLoadFailed = true;
    } finally {
      if (requestId == _rangeRequestId) _minuteCustomLoading = false;

      if (mounted) {
        setState(() {});
      }
    }
  }

  Future<List<Map<String, double>>> _fetchCompleteHumRange(
    DateTime start,
    DateTime end,
    int requestId,
  ) async {
    if (!end.isAfter(start)) {
      _resetRangeStats();
      return [];
    }
    if (end.difference(start).inHours >= _kHumHourlyMinSpanHours) {
      return _fetchHourlyHumRange(start, end, requestId);
    }
    double? sMax;
    double? sMin;
    double sSum = 0;
    int sCount = 0;

    const int graphBucketCount = 300;
    const int pageSize = 1000;

    final totalMs = end.difference(start).inMilliseconds;

    final bucketSum = List<double>.filled(graphBucketCount, 0);

    final bucketCount = List<int>.filled(graphBucketCount, 0);

    final bucketMin = List<double?>.filled(graphBucketCount, null);

    final bucketMax = List<double?>.filled(graphBucketCount, null);

    final bucketXSum = List<double>.filled(graphBucketCount, 0);

    // Air temperature, kept alongside the humidity.
    double? aMax;
    double? aMin;
    double aSum = 0;
    int aCount = 0;
    final bucketASum = List<double>.filled(graphBucketCount, 0);
    final bucketACount = List<int>.filled(graphBucketCount, 0);

    DateTime cursor = start.subtract(const Duration(milliseconds: 1));

    while (true) {
      final readings = await sensorHistoryPage(cursor, end, limit: pageSize);

      if (requestId != _rangeRequestId) return [];

      if (readings.isEmpty) {
        break;
      }

      for (final data in readings) {
        final raw = data['ambientHumidity'];
        final timestamp = (data['timestamp'] as Timestamp?)?.toDate();

        if (timestamp == null) {
          continue;
        }

        cursor = timestamp;

        if (timestamp.isBefore(start) || timestamp.isAfter(end)) {
          continue;
        }

        final elapsedForBucket = timestamp.difference(start).inMilliseconds;
        final bucketForAmbient =
            ((elapsedForBucket / totalMs) * graphBucketCount).floor().clamp(
              0,
              graphBucketCount - 1,
            );

        final ambient = _ambientOf(data);
        if (ambient != null) {
          if (aMax == null || ambient > aMax) aMax = ambient;
          if (aMin == null || ambient < aMin) aMin = ambient;
          aSum += ambient;
          aCount++;
          bucketASum[bucketForAmbient] += ambient;
          bucketACount[bucketForAmbient]++;
        }

        if (raw == null) {
          continue;
        }

        final value = (raw as num).toDouble();
        if (data['ambientHumidityValid'] == false ||
            value <= 0 ||
            value > 100) {
          continue;
        }

        // -----------------------------------------------
        // EXACT RANGE STATISTICS
        // -----------------------------------------------

        if (sMax == null || value > sMax) sMax = value;
        if (sMin == null || value < sMin) sMin = value;
        sSum += value;
        sCount++;

        // -----------------------------------------------
        // GRAPH AGGREGATION
        // -----------------------------------------------

        final elapsedMs = timestamp.difference(start).inMilliseconds;

        int bucketIndex = ((elapsedMs / totalMs) * graphBucketCount).floor();

        if (bucketIndex < 0) {
          bucketIndex = 0;
        }

        if (bucketIndex >= graphBucketCount) {
          bucketIndex = graphBucketCount - 1;
        }

        final x = timestamp.difference(start).inSeconds / 3600.0;

        bucketSum[bucketIndex] += value;
        bucketCount[bucketIndex]++;
        bucketXSum[bucketIndex] += x;

        final currentMin = bucketMin[bucketIndex];
        final currentMax = bucketMax[bucketIndex];

        if (currentMin == null || value < currentMin) {
          bucketMin[bucketIndex] = value;
        }

        if (currentMax == null || value > currentMax) {
          bucketMax[bucketIndex] = value;
        }
      }

      if (readings.length < pageSize) {
        break;
      }
    }

    if (requestId != _rangeRequestId) return [];
    _rangeStatMax = sMax;
    _rangeStatMin = sMin;
    _rangeStatSum = sSum;
    _rangeStatCount = sCount;
    _rangeAStatMax = aMax;
    _rangeAStatMin = aMin;
    _rangeAStatSum = aSum;
    _rangeAStatCount = aCount;

    final points = <Map<String, double>>[];

    for (int i = 0; i < graphBucketCount; i++) {
      final count = bucketCount[i];

      if (count == 0) {
        continue;
      }

      final average = bucketSum[i] / count;
      final x = bucketXSum[i] / count;

      points.add({
        'x': x,
        'humidity': average,
        'avg': average,
        'min': bucketMin[i]!,
        'max': bucketMax[i]!,
        if (bucketACount[i] > 0) 'ambient': bucketASum[i] / bucketACount[i],
      });
    }

    return points;
  }

  // Reads every humidity_second document newer than the last one counted,
  // and adds each one to the graph and to the exact stats.
  Future<void> _syncToday() async {
    // Prevent multiple Today sync operations from running at the same time.
    if (_syncing) return;

    _syncing = true;

    try {
      final now = DateTime.now();
      final todayKey = SensorMemory.todayKey();

      final midnight = DateTime(now.year, now.month, now.day);

      // ─────────────────────────────────────────────────────────────
      // NEW DAY CHECK
      // ─────────────────────────────────────────────────────────────

      if (_minuteBufferDayKey != todayKey) {
        _minuteBufferToday.clear();
        _livePoints.clear();

        _resetStats();

        _lastDocTs = null;

        _minuteBufferDayKey = todayKey;

        // Complete Firestore history for this new day
        // has not been fetched yet.
        _todayHistoryFetchedDayKey = '';
      }

      // ─────────────────────────────────────────────────────────────
      // CHECK IF COMPLETE TODAY HISTORY IS REQUIRED
      // ─────────────────────────────────────────────────────────────

      final bool needsFullHistory = _todayHistoryFetchedDayKey != todayKey;
      _fullSyncRunning = needsFullHistory;

      // ─────────────────────────────────────────────────────────────
      // DUPLICATE-PREVENTION
      //
      // If _restoreToday() restored cached readings/statistics but
      // the complete Firestore history has not yet been fetched,
      // clear those restored values before rebuilding Today from
      // Firestore.
      //
      // This prevents the same readings from being counted twice.
      // ─────────────────────────────────────────────────────────────

      if (needsFullHistory) {
        _minuteBufferToday.clear();

        _resetStats();

        _lastDocTs = null;
      }

      // Complete history starts before midnight.
      // Incremental history uses a fixed timestamp boundary.
      final queryStart = needsFullHistory
          ? midnight.subtract(const Duration(milliseconds: 1))
          : (_lastDocTs ?? midnight.subtract(const Duration(milliseconds: 1)));

      var cursor = queryStart;

      // ─────────────────────────────────────────────────────────────
      // TODAY'S READINGS
      // Shared with the Temperature screen and the Dashboard, so the same
      // sensor_readings_seconds documents are only downloaded once.
      // ─────────────────────────────────────────────────────────────

      final readings = await TodayReadingsStore.readingsAfter(queryStart);

      for (final r in readings) {
        final d = r.data;
        final ts = r.ts;

        if (ts.isAfter(cursor)) {
          cursor = ts;
        }

        // Air temperature is counted even when humidity is invalid.
        final ambient = _ambientOf(d);
        if (ambient != null) _addToAmbientStats(ambient);

        final raw = d['ambientHumidity'];

        if (raw == null) {
          continue;
        }

        final humidity = (raw as num).toDouble();
        if (d['ambientHumidityValid'] == false ||
            humidity <= 0 ||
            humidity > 100) {
          continue;
        }

        // Exact Today statistics.
        _addToStats(humidity);

        // Today chart point.
        _minuteBufferToday.add({
          'x': ts.difference(midnight).inSeconds / 3600.0,
          'humidity': humidity,
          'ambient': ?ambient,
        });
      }

      _lastDocTs = cursor;

      // ─────────────────────────────────────────────────────────────
      // FULL HISTORY COMPLETED SUCCESSFULLY
      // ─────────────────────────────────────────────────────────────

      if (needsFullHistory) {
        _todayHistoryFetchedDayKey = todayKey;
      }

      // ─────────────────────────────────────────────────────────────
      // DASHBOARD MAXIMUM
      // ─────────────────────────────────────────────────────────────

      // Only raise the shared max. Lowering it here made the Dashboard and
      // this screen fight: the Dashboard also counts live readings and
      // hourly summaries that never show up in sensor_readings_seconds.
      SensorMemory.resetIfNewDay();
      if (_statMax != null && _statMax! > SensorMemory.lastHumidityMaxToday) {
        SensorMemory.lastHumidityMaxDate = todayKey;
        SensorMemory.setHumidityMaxToday(_statMax!);
        SensorMemory.save();
      }
      if (_aStatMax != null && _aStatMax! > SensorMemory.lastAirTempMaxToday) {
        SensorMemory.lastAirTempMaxDate = todayKey;
        SensorMemory.setAirTempMaxToday(_aStatMax!);
        SensorMemory.save();
      }

      // Drop live points that Firestore has now delivered, so no reading is
      // drawn twice. The 6s margin covers the small gap between the phone's
      // receive time and the ESP32's document timestamp.
      if (_lastDocTs != null) {
        final lastMs = _lastDocTs!.millisecondsSinceEpoch + 6000;
        _livePoints.removeWhere((p) => p['ts']! <= lastMs);
      }

      // Refresh screen.
      if (mounted) {
        setState(() {});
      }

      // ─────────────────────────────────────────────────────────────
      // LOCAL PERSISTENCE
      // ─────────────────────────────────────────────────────────────

      final persistNow = DateTime.now();

      if (persistNow.difference(_lastPersist) > const Duration(seconds: 30)) {
        _lastPersist = persistNow;

        _persistToday();
      }
    } catch (e) {
      debugPrint('[Hum sync] failed: $e');
    } finally {
      // Always unlock synchronization.
      _syncing = false;
      _fullSyncRunning = false;
    }
  }

  Future<List<Map<String, double>>> _fetchHourlyHumRange(
    DateTime start,
    DateTime end,
    int requestId,
  ) async {
    final now = DateTime.now();
    final effectiveEnd = end.isAfter(now) ? now : end;

    if (!effectiveEnd.isAfter(start)) {
      _resetRangeStats();
      return [];
    }

    final points = <Map<String, double>>[];
    double? overallMin;
    double? overallMax;
    double overallSum = 0;
    int overallCount = 0;
    double? overallAMin;
    double? overallAMax;
    double overallASum = 0;
    int overallACount = 0;

    // Air temperature summary of one hour (or raw segment).
    void recordAmbient(
      double minValue,
      double maxValue,
      double sum,
      int count,
    ) {
      if (count <= 0) return;
      if (overallAMin == null || minValue < overallAMin!) {
        overallAMin = minValue;
      }
      if (overallAMax == null || maxValue > overallAMax!) {
        overallAMax = maxValue;
      }
      overallASum += sum;
      overallACount += count;
    }

    void record(
      double minValue,
      double maxValue,
      double sum,
      int count,
      double x, {
      double? ambientAvg,
    }) {
      if (count <= 0) return;

      if (overallMin == null || minValue < overallMin!) {
        overallMin = minValue;
      }
      if (overallMax == null || maxValue > overallMax!) {
        overallMax = maxValue;
      }

      overallSum += sum;
      overallCount += count;

      final average = sum / count;
      points.add({
        'x': x,
        'humidity': average,
        'avg': average,
        'min': minValue,
        'max': maxValue,
        'ambient': ?ambientAvg,
      });
    }

    final firstHour = DateTime(start.year, start.month, start.day, start.hour);

    final summaries = await MonitoringHistoryStore.hourly(
      firstHour,
      effectiveEnd,
    );
    if (requestId != _rangeRequestId) return [];
    var hasGaps = false;

    Future<void> loadRaw(DateTime segmentStart, DateTime segmentEnd) async {
      // Partial hours that fall in today come from the shared store,
      // so no new Firestore query is needed.
      final n = DateTime.now();
      final todayMidnight = DateTime(n.year, n.month, n.day);
      if (!segmentStart.isBefore(todayMidnight)) {
        final rs = await TodayReadingsStore.readingsAfter(
          segmentStart.subtract(const Duration(milliseconds: 1)),
        );
        double? mn;
        double? mx;
        double sum = 0;
        int cnt = 0;
        double xs = 0;
        double? amn;
        double? amx;
        double asum = 0;
        int acnt = 0;
        for (final r in rs) {
          if (!r.ts.isBefore(segmentEnd)) break;
          final d = r.data;
          final ambient = _ambientOf(d);
          if (ambient != null) {
            if (amn == null || ambient < amn) amn = ambient;
            if (amx == null || ambient > amx) amx = ambient;
            asum += ambient;
            acnt++;
          }
          final raw = d['ambientHumidity'];
          if (raw is! num || d['ambientHumidityValid'] == false) continue;
          final v = raw.toDouble();
          if (!v.isFinite || v <= 0 || v > 100) continue;
          if (mn == null || v < mn) mn = v;
          if (mx == null || v > mx) mx = v;
          sum += v;
          cnt++;
          xs += r.ts.difference(start).inMilliseconds / 3600000.0;
        }
        if (requestId != _rangeRequestId) return;
        if (acnt > 0) recordAmbient(amn!, amx!, asum, acnt);
        if (cnt > 0) {
          record(
            mn!,
            mx!,
            sum,
            cnt,
            xs / cnt,
            ambientAvg: acnt > 0 ? asum / acnt : null,
          );
        }
        return;
      }

      var cursor = segmentStart.subtract(const Duration(milliseconds: 1));

      double? localMin;
      double? localMax;
      double localSum = 0;
      int localCount = 0;
      double xSum = 0;
      double? localAMin;
      double? localAMax;
      double localASum = 0;
      int localACount = 0;

      while (true) {
        final readings = await sensorHistoryPage(
          cursor,
          segmentEnd.subtract(const Duration(milliseconds: 1)),
        );

        if (requestId != _rangeRequestId) return;
        if (readings.isEmpty) break;

        for (final d in readings) {
          final ts = (d['timestamp'] as Timestamp?)?.toDate();
          final raw = d['ambientHumidity'];

          final ambient = ts == null ? null : _ambientOf(d);
          if (ambient != null) {
            if (localAMin == null || ambient < localAMin) localAMin = ambient;
            if (localAMax == null || ambient > localAMax) localAMax = ambient;
            localASum += ambient;
            localACount++;
          }

          if (ts == null || raw is! num || d['ambientHumidityValid'] == false) {
            continue;
          }

          final value = raw.toDouble();

          if (!value.isFinite || value <= 0 || value > 100) {
            continue;
          }
          if (localMin == null || value < localMin) {
            localMin = value;
          }
          if (localMax == null || value > localMax) {
            localMax = value;
          }
          localSum += value;
          localCount++;
          xSum += ts.difference(start).inMilliseconds / 3600000.0;
        }
        cursor = (readings.last['timestamp'] as Timestamp).toDate();
        if (readings.length < 1000) break;
      }
      if (requestId != _rangeRequestId) return;
      if (localACount > 0) {
        recordAmbient(localAMin!, localAMax!, localASum, localACount);
      }
      if (localCount > 0) {
        record(
          localMin!,
          localMax!,
          localSum,
          localCount,
          xSum / localCount,
          ambientAvg: localACount > 0 ? localASum / localACount : null,
        );
      }
    }

    var hourStart = firstHour;

    while (hourStart.isBefore(effectiveEnd)) {
      if (requestId != _rangeRequestId) return [];

      final nextHour = DateTime(
        hourStart.year,
        hourStart.month,
        hourStart.day,
        hourStart.hour + 1,
      );

      final segmentStart = start.isAfter(hourStart) ? start : hourStart;

      final segmentEnd = effectiveEnd.isBefore(nextHour)
          ? effectiveEnd
          : nextHour;

      if (segmentEnd.isAfter(segmentStart)) {
        final fullHour =
            segmentStart.isAtSameMomentAs(hourStart) &&
            segmentEnd.isAtSameMomentAs(nextHour) &&
            !nextHour.isAfter(now);

        final summary = summaries[hourStart.millisecondsSinceEpoch];

        final minValue = (summary?['humMin'] as num?)?.toDouble();
        final maxValue = (summary?['humMax'] as num?)?.toDouble();
        final sum = (summary?['humSum'] as num?)?.toDouble();
        final count = (summary?['humCount'] as num?)?.toInt();

        if (fullHour &&
            minValue != null &&
            maxValue != null &&
            sum != null &&
            count != null &&
            count > 0 &&
            minValue.isFinite &&
            maxValue.isFinite &&
            sum.isFinite) {
          final midpoint = hourStart.add(
            Duration(
              milliseconds: nextHour.difference(hourStart).inMilliseconds ~/ 2,
            ),
          );

          // Air temperature summary written by the ESP32 for the same hour.
          final aMin = (summary?['tempMin'] as num?)?.toDouble();
          final aMax = (summary?['tempMax'] as num?)?.toDouble();
          final aSum = (summary?['tempSum'] as num?)?.toDouble();
          final aCount = (summary?['tempCount'] as num?)?.toInt() ?? 0;
          final hasAmbient =
              aMin != null && aMax != null && aSum != null && aCount > 0;
          if (hasAmbient) recordAmbient(aMin, aMax, aSum, aCount);

          record(
            minValue,
            maxValue,
            sum,
            count,
            midpoint.difference(start).inMilliseconds / 3600000.0,
            ambientAvg: hasAmbient ? aSum / aCount : null,
          );
        } else if (!fullHour) {
          // At most two partial hours. Never scan raw history to replace
          // missing summaries across a week or month.
          await loadRaw(segmentStart, segmentEnd);
        } else {
          hasGaps = true;
        }
      }

      hourStart = nextHour;
    }

    if (requestId != _rangeRequestId) return [];

    _rangeHasGaps = hasGaps;
    points.sort((a, b) => a['x']!.compareTo(b['x']!));

    _rangeStatMin = overallMin;
    _rangeStatMax = overallMax;
    _rangeStatSum = overallSum;
    _rangeStatCount = overallCount;
    _rangeAStatMin = overallAMin;
    _rangeAStatMax = overallAMax;
    _rangeAStatSum = overallASum;
    _rangeAStatCount = overallACount;

    return points;
  }

  void _onLiveDataChanged() {
    if (!mounted) return;

    // If sensor is offline, remove the live humidity immediately.
    // This also prevents stale latestData from putting the old value back.
    if (LiveSensorService.sensorStatus.value == "Sensor Offline") {
      if (_currentHumidity != null || _currentAmbient != null) {
        setState(() {
          _currentHumidity = null;
          _currentAmbient = null;
        });
      }
      return;
    }

    final data = LiveSensorService.latestData.value;

    if (data == null) {
      if (_currentHumidity != null) {
        setState(() {
          _currentHumidity = null;
        });
      }
      return;
    }
    final newAmbient = _ambientOf(data);
    if (newAmbient != null) _raiseSharedAirMax(newAmbient);
    if (newAmbient != _currentAmbient) {
      setState(() => _currentAmbient = newAmbient);
    }

    if ((data['ambientHumidityValid'] as bool? ?? true) == false) {
      if (_currentHumidity != null) {
        setState(() {
          _currentHumidity = null;
        });
      }
      return;
    }

    final humLive = (data['ambientHumidity'] as num?)?.toDouble();

    if (humLive == null || humLive <= 0 || humLive > 100) {
      if (_currentHumidity != null) {
        setState(() {
          _currentHumidity = null;
        });
      }
      return;
    }

    setState(() {
      _currentHumidity = humLive;
      _lastUpdated = DateTime.now();
      _isLoading = false;
      _addLivePoint(humLive, data);
    });
    _followLiveIfNear();

    SensorMemory.resetIfNewDay();

    if (humLive > SensorMemory.lastHumidityMaxToday) {
      SensorMemory.setHumidityMaxToday(humLive);
      SensorMemory.save();
    }
  }

  void _onHumidityMaxNotifierChanged() {
    if (!mounted) return;
    final v = humidityMaxTodayNotifier.value;
    if (v > 0 && _selectedTimeRange == 2) {
      widget.onMaxHumidityChanged?.call(v);
      setState(() {});
    }
  }

  Future<void> _loadSprinklerState() async {
    await SprinklerMemory.load();
    if (!mounted) return;
    if (SprinklerMemory.activatedAt != null) {
      _startDurationTimer(SprinklerMemory.activatedAt!);
    }
  }

  void _startDurationTimer(DateTime activatedAt) {
    _durationTimer?.cancel();
    _sprinklerActivatedAt = activatedAt;
    _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final elapsed = DateTime.now().difference(_sprinklerActivatedAt!);
      final mins = elapsed.inMinutes;
      final secs = elapsed.inSeconds % 60;
      SprinklerMemory.duration = mins > 0 ? '${mins}m ${secs}s' : '${secs}s';
    });
  }

  void _stopDurationTimer({bool keepDuration = false}) {
    _durationTimer?.cancel();
    _durationTimer = null;
    if (keepDuration && _sprinklerActivatedAt != null) {
      final elapsed = DateTime.now().difference(_sprinklerActivatedAt!);
      final mins = elapsed.inMinutes;
      final secs = elapsed.inSeconds % 60;
      SprinklerMemory.duration = mins > 0 ? '${mins}m ${secs}s' : '${secs}s';
    }
    _sprinklerActivatedAt = null;
  }

  Future<void> _initData() async {
    if (_selectedTimeRange != 2) {
      await _loadMinuteChartForRange(_selectedTimeRange);
    } else {
      // Await here (rather than fire-and-forget) so a live reading that
      // arrives right after this screen mounts can't get appended to the
      // buffer before the day's history has finished loading — that race
      // used to make Average/Lowest/Highest briefly show just the newest
      // reading until the (slower) history fetch caught up. On repeat
      // visits the same day, this returns almost instantly thanks to the
      // _todayHistoryFetchedDayKey guard above.
      final restored = await _restoreToday();

      // If today's data is already in memory (previous visit) or was just
      // restored from local storage, show it immediately and only fetch
      // what was missed, instead of waiting on a full reload.
      final todayKey = SensorMemory.todayKey();
      if (restored) _todayHistoryFetchedDayKey = todayKey;
      if (_minuteBufferToday.isNotEmpty && _minuteBufferDayKey == todayKey) {
        _seedLivePointFromLatest();
        if (mounted) setState(() => _isLoading = false);
        _scrollToNowSoon();
      }

      await _syncToday();
      _scrollToNowSoon(); // data is complete now, go to the latest reading
    }
    if (!mounted) return;
    setState(() => _isLoading = false);
    if (LiveSensorService.latestData.value != null) {
      _onLiveDataChanged();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _durationTimer?.cancel();
    _hourlyRefreshTimer?.cancel();
    _todaySyncTimer?.cancel();
    _todayChartScrollController.dispose();
    _customChartScrollController.dispose();
    _todayTempScrollController.dispose();
    _customTempScrollController.dispose();
    humidityMaxTodayNotifier.removeListener(_onHumidityMaxNotifierChanged);
    LiveSensorService.latestData.removeListener(_onLiveDataChanged);
    LiveSensorService.connectionStatus.removeListener(_onSharedStatusChanged);
    LiveSensorService.sensorStatus.removeListener(_onSharedStatusChanged);
    super.dispose();
  }

  void _clearStatsForRangeSwitch() {
    _chartData.clear();
    _minuteBufferCustom.clear();
    _minuteCustomRangeKey = '';
    _minuteBufferRangeStart = null;
    _rangeHasGaps = false;
    _rangeLoadFailed = false;
    _minuteCustomLoading = false;

    // Clear exact Week/Month/Custom statistics too.
    _resetRangeStats();
    _holdX = null;
    _holdValue = null;
    _rangeRequestId++;
  }

  // ── Sprinkler ───────────────────────────────────────────────────────────────

  Future<void> _toggleSprinkler(bool turnOn) async {
    if (turnOn) {
      final error = LiveSensorService.manualSprinklerActivationError();
      if (error != null) {
        CustomSnackbar.show(context: context, message: error, isError: true);
        return;
      }
    }

    setState(() => _isSprinklerLoading = true);
    try {
      // Fire the LAN command first — this is what makes the relay flip
      // instantly instead of waiting for the ESP32's 15s Firestore poll.
      unawaited(
        http
            .post(
              Uri.parse('http://$esp32Ip/sprinkler'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'state': turnOn ? 'on' : 'off'}),
            )
            .timeout(const Duration(seconds: 2))
            .then((_) {})
            .catchError((e) {
              debugPrint('[Sprinkler] LAN command failed: $e');
            }),
      );

      await FirebaseFirestore.instance
          .collection('sprinkler_command')
          .doc('pending')
          .set({'state': turnOn ? 'on' : 'off'});

      sprinklerToggledAt = DateTime.now();
      sprinklerNotifier.value = turnOn;
      final now = DateTime.now();

      if (turnOn) {
        final hour = now.hour % 12 == 0 ? 12 : now.hour % 12;
        final minute = now.minute.toString().padLeft(2, '0');
        final period = now.hour < 12 ? 'AM' : 'PM';
        final timeStr = '$hour:$minute $period';
        const months = [
          'Jan',
          'Feb',
          'Mar',
          'Apr',
          'May',
          'Jun',
          'Jul',
          'Aug',
          'Sep',
          'Oct',
          'Nov',
          'Dec',
        ];
        final dateStr =
            '${months[now.month - 1]} ${now.day.toString().padLeft(2, '0')}';

        SprinklerMemory.lastActivated = timeStr;
        SprinklerMemory.date = dateStr;
        SprinklerMemory.duration = '0s';
        SprinklerMemory.status = "ON";
        SprinklerMemory.activatedAt = now;
        await SprinklerMemory.save();

        _startDurationTimer(now);
      } else {
        String finalDuration = '--';
        if (_sprinklerActivatedAt != null) {
          final elapsed = now.difference(_sprinklerActivatedAt!);
          final mins = elapsed.inMinutes;
          final secs = elapsed.inSeconds % 60;
          finalDuration = mins > 0 ? '${mins}m ${secs}s' : '${secs}s';
        }
        SprinklerMemory.duration = finalDuration;
        SprinklerMemory.status = "OFF";
        SprinklerMemory.activatedAt = null;
        await SprinklerMemory.save();

        _stopDurationTimer(keepDuration: true);
      }
      if (mounted) {
        CustomSnackbar.show(
          context: context,
          message: turnOn
              ? SprinklerMessages.starting
              : SprinklerMessages.stopping,
        );
      }
    } catch (_) {
      _showSnackBar(SprinklerMessages.commandFailed);
    } finally {
      if (mounted) setState(() => _isSprinklerLoading = false);
    }
  }

  void _showSnackBar(String msg) {
    if (mounted) {
      CustomSnackbar.show(context: context, isError: true, message: msg);
    }
  }

  // Theme-aware helpers backed by the shared Prism tokens.
  Color _textSecondary(bool isDark) => context.prism.textSecondary;

  Widget _buildConnectionBadge() {
    final StatusTone tone;
    if (_connectionStatus == "Live") {
      tone = StatusTone.success;
    } else if (_connectionStatus == "Reconnecting..." ||
        _connectionStatus == "Connecting...") {
      tone = StatusTone.warning;
    } else {
      tone = StatusTone.danger;
    }
    return StatusPill(label: _connectionStatus, tone: tone, dense: true);
  }

  Future<void> _refresh() async {
    if (_selectedTimeRange == 2) {
      await _syncToday();
    } else {
      await _loadMinuteChartForRange(_selectedTimeRange);
    }
  }

  bool _isSprinklerDialogOpen = false;

  Future<void> _confirmSprinkler() async {
    if (_isSprinklerLoading || _isSprinklerDialogOpen) return;
    _isSprinklerDialogOpen = true;
    final isOn = sprinklerNotifier.value;
    try {
      await handleManualSprinklerAction(
        context,
        isOn: isOn,
        sensorOnline: _sensorStatus == 'Sensor Online',
        dryingElapsed: widget.sprinklerController?.activeDryingElapsed,
        activationError: LiveSensorService.manualSprinklerActivationError,
        isStillCurrent: () => mounted && sprinklerNotifier.value == isOn,
        onToggle: _toggleSprinkler,
      );
    } finally {
      _isSprinklerDialogOpen = false;
    }
  }

  // ── Custom range picker ─────────────────────────────────────────────────────

  Future<void> _showCustomRangePicker() async {
    final applied = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _HumidityCustomRangeSheet(
        initialStart: _customStart,
        initialEnd: _customEnd,
        onApply: (start, end) {
          setState(() {
            _customStart = start;
            _customEnd = end;
            _selectedTimeRange = 3;
            _clearStatsForRangeSwitch();
          });
          _loadMinuteChartForRange(3);
        },
      ),
    );

    if (!mounted) return;

    // If the sheet was dismissed (X button, back gesture, or tap outside)
    // without the user ever applying a range, don't leave the UI parked
    // on an empty Custom tab — fall back to Today.
    final wasApplied = applied == true;
    if (!wasApplied && _customStart != null && _customEnd != null) {
      _loadMinuteChartForRange(3);
    }
    if (!wasApplied && _customStart == null) {
      setState(() {
        _selectedTimeRange = 2;
        _clearStatsForRangeSwitch();
      });
    }
  }

  // ── Build ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!widget.embeddedInHub) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 8, 12, 0),
                    child: AppTopBar(title: 'Monitoring'),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildTitle(),
                      const SizedBox(height: 16),
                      if (!widget.embeddedInHub) ...[
                        CustomTabBar(
                          selectedIndex: _selectedTab,
                          tabs: const ['Temperature', 'Humidity'],
                          onTabSelected: (index) {
                            setState(() => _selectedTab = index);
                            if (index == 0) {
                              widget.onSwitchToTemperature?.call();
                            }
                          },
                        ),
                        const SizedBox(height: 16),
                      ],
                      const PrismSectionHeader(
                        title: 'Current readings',
                        subtitle:
                            'Live air humidity, air temperature and sprinkler status',
                      ),
                      const SizedBox(height: 12),
                      _buildStatusCard(isDark),
                      const SizedBox(height: 20),
                      const PrismSectionHeader(
                        title: 'History',
                        subtitle:
                            'Charts and summaries for the selected time period',
                      ),
                      const SizedBox(height: 12),
                      _buildTimeRangeSelector(isDark),
                      if (_selectedTimeRange == 3 &&
                          _customStart != null &&
                          _customEnd != null) ...[
                        const SizedBox(height: 8),
                        _buildCustomRangeBanner(),
                      ],
                      const SizedBox(height: 16),
                      PrismSegmentedTabs(
                        tabs: const [
                          'Air Humidity – DHT22',
                          'Air Temperature – DHT22',
                        ],
                        icons: const [
                          Icons.water_drop_outlined,
                          Icons.thermostat_outlined,
                        ],
                        selectedIndex: _selectedHistorySection,
                        onTabSelected: (index) => setState(() {
                          _selectedHistorySection = index;
                        }),
                      ),
                      const SizedBox(height: 12),
                      if (_selectedHistorySection == 0) ...[
                        _buildChart(isDark),
                        const SizedBox(height: 16),
                        _buildHumidityReview(isDark),
                      ] else ...[
                        _buildChart(isDark, ambient: true),
                        const SizedBox(height: 16),
                        _buildTemperatureReview(isDark),
                      ],
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTitle() {
    final c = context.prism;
    final sensorOnline = _sensorStatus == "Sensor Online";
    final isNoInternet = _connectionStatus == "No Connection";
    // When there's no internet at all, the ESP32 might be perfectly fine —
    // we simply have no way to check it. Saying "Sensor Offline" in that
    // case wrongly implies the device itself is broken. Show the same
    // "No Internet" reason on both badges instead of two conflicting
    // messages.
    final sensorLabel = isNoInternet
        ? "No Internet"
        : (sensorOnline ? "Sensor Online" : "Sensor Offline");
    final sensorTone = isNoInternet
        ? StatusTone.warning
        : (sensorOnline ? StatusTone.success : StatusTone.danger);

    final statusBadges = Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        _buildConnectionBadge(),
        StatusPill(
          label: sensorLabel,
          tone: sensorTone,
          icon: sensorOnline ? Icons.sensors : Icons.sensors_off,
          dense: true,
        ),
      ],
    );

    // The hub's segmented control already names the live section, so keep
    // only the connection and sensor-status badges here.
    if (widget.embeddedInHub) return statusBadges;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.water_drop_outlined, size: 30, color: c.humidity),
            const SizedBox(width: 10),
            Text(
              'Humidity',
              style: PrismText.pageTitle.copyWith(color: c.textPrimary),
            ),
          ],
        ),
        const SizedBox(height: 8),
        statusBadges,
      ],
    );
  }

  Widget _buildStatusCard(bool isDark) {
    final c = context.prism;
    final hasHum = _currentHumidity != null;
    final hasAir = _currentAmbient != null;
    final humRange = monitoringPreferredRangeText(
      MonitoringThresholds.humidityLow,
      MonitoringThresholds.humidityHigh,
      '%',
    );
    final airRange = monitoringPreferredRangeText(
      MonitoringThresholds.airTempLow,
      MonitoringThresholds.airTempHigh,
      '°C',
    );
    final humSeverity = hasHum
        ? monitoringSeverityFor(
            _currentHumidity!,
            low: MonitoringThresholds.humidityLow,
            high: MonitoringThresholds.humidityHigh,
            elevatedMargin: 5,
            criticalMargin: 10,
          )
        : MonitoringSeverity.normal;
    final airSeverity = hasAir
        ? monitoringSeverityFor(
            _currentAmbient!,
            low: MonitoringThresholds.airTempLow,
            high: MonitoringThresholds.airTempHigh,
            elevatedMargin: 3,
            criticalMargin: 6,
          )
        : MonitoringSeverity.normal;
    StatusTone toneForSeverity(MonitoringSeverity severity) =>
        switch (severity) {
          MonitoringSeverity.normal => StatusTone.success,
          MonitoringSeverity.low => StatusTone.info,
          MonitoringSeverity.elevated => StatusTone.warning,
          MonitoringSeverity.critical => StatusTone.danger,
        };
    final humTone = hasHum ? toneForSeverity(humSeverity) : StatusTone.neutral;
    final airTone = hasAir ? toneForSeverity(airSeverity) : StatusTone.neutral;
    final humFg = c.toneFg(humTone);
    final airFg = c.toneFg(airTone);
    final humLabel = hasHum ? monitoringSeverityLabel(humSeverity) : '';
    final airLabel = hasAir ? monitoringSeverityLabel(airSeverity) : '';
    final humCardStatus = _isLoading
        ? null
        : (hasHum ? (humLabel.isEmpty ? 'Live' : humLabel) : 'No reading');
    final humText = hasHum ? '${_currentHumidity!.toStringAsFixed(1)}%' : '--';
    final airText = hasAir ? '${_currentAmbient!.toStringAsFixed(1)}°C' : '--';
    final airCardStatus = _isLoading
        ? null
        : (hasAir ? (airLabel.isEmpty ? 'Live' : airLabel) : 'No reading');
    final humHint = hasHum
        ? switch (humSeverity) {
            MonitoringSeverity.low =>
              'Low — air humidity is below the preferred range ($humRange). Check ventilation and bedding.',
            MonitoringSeverity.elevated =>
              'Elevated — air humidity is above the preferred range ($humRange). Improve airflow and ventilation.',
            MonitoringSeverity.critical =>
              _currentHumidity! > MonitoringThresholds.humidityHigh
                  ? 'Critical — air humidity is far above the preferred range ($humRange). Improve airflow now.'
                  : 'Critical — air humidity is far below the preferred range ($humRange). Check ventilation and bedding now.',
            MonitoringSeverity.normal =>
              'Normal — within the preferred range ($humRange).',
          }
        : '';
    final airHint = hasAir
        ? switch (airSeverity) {
            MonitoringSeverity.low =>
              'Low — air temperature is below the preferred range ($airRange). Keep the air warm.',
            MonitoringSeverity.elevated =>
              'Elevated — air temperature is above the preferred range ($airRange). Cool the air or add fans.',
            MonitoringSeverity.critical =>
              _currentAmbient! > MonitoringThresholds.airTempHigh
                  ? 'Critical — air temperature is far above the preferred range ($airRange). Cool the air now or add fans.'
                  : 'Critical — air temperature is far below the preferred range ($airRange). Keep the air warm now.',
            MonitoringSeverity.normal =>
              'Normal — within the preferred range ($airRange).',
          }
        : '';
    final now = DateTime.now();
    final dateLabel = DateFormat('MMM d, yyyy').format(now);

    // Same live-reading design as the Dashboard: the reading and status pill
    // on the left, with the date above the red Activate button on the right.
    // Air temperature sits beside air humidity on wide screens and stacks
    // below it on phones, always keeping both readings the same height.
    final humidityCard = SensorReadingCard(
      label: 'Air Humidity – DHT22',
      value: humText,
      icon: Icons.water_drop_outlined,
      accent: c.humidity,
      statusLabel: humCardStatus,
      statusTone: humTone,
      footer: 'Preferred $humRange',
      loading: _isLoading,
      muted: !hasHum,
      trailing: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            dateLabel,
            textAlign: TextAlign.right,
            style: TextStyle(
              color: c.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 10),
          SprinklerInlineControl(
            controller: widget.sprinklerController,
            desiredState: sprinklerNotifier,
            loading: _isSprinklerLoading,
            activatedAt: _sprinklerActivatedAt,
            onPressed: _confirmSprinkler,
          ),
        ],
      ),
    );
    final airCard = SensorReadingCard(
      label: 'Air Temperature – DHT22',
      value: airText,
      icon: Icons.air,
      accent: c.airTemp,
      statusLabel: airCardStatus,
      statusTone: hasAir ? airTone : StatusTone.neutral,
      footer: 'Preferred $airRange',
      loading: _isLoading,
      muted: !hasAir,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            // Side by side only when both readings and the sprinkler control
            // still have comfortable room; phones stack them instead.
            if (constraints.maxWidth < 600) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [humidityCard, const SizedBox(height: 12), airCard],
              );
            }
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 11, child: humidityCard),
                  const SizedBox(width: 12),
                  Expanded(flex: 9, child: airCard),
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: LastUpdatedText(
            timestamp:
                _lastUpdated ?? ((hasHum || hasAir) ? DateTime.now() : null),
            style: PrismText.caption.copyWith(color: c.textMuted),
          ),
        ),
        if (hasHum && humSeverity != MonitoringSeverity.normal)
          _buildGuidanceRow(
            icon: Icons.info_outline_rounded,
            color: humFg,
            text: humHint,
          ),
        if (hasAir && airSeverity != MonitoringSeverity.normal)
          _buildGuidanceRow(
            icon: Icons.info_outline_rounded,
            color: airFg,
            text: airHint,
          ),
        if ((hasHum || hasAir) &&
            (!hasHum || humSeverity == MonitoringSeverity.normal) &&
            (!hasAir || airSeverity == MonitoringSeverity.normal))
          _buildGuidanceRow(
            icon: Icons.check_circle_outline_rounded,
            color: c.toneFg(StatusTone.success),
            text: hasHum && hasAir
                ? 'Both readings are within their preferred ranges.'
                : hasHum
                ? 'Air humidity is within its preferred range ($humRange).'
                : 'Air temperature is within its preferred range ($airRange).',
          ),
      ],
    );
  }

  Widget _buildGuidanceRow({
    required IconData icon,
    required Color color,
    required String text,
  }) {
    final c = context.prism;
    return Padding(
      padding: const EdgeInsets.only(left: 4, top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 14, color: color),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: PrismText.caption.copyWith(
                color: c.textSecondary,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTimeRangeSelector(bool isDark) {
    return PrismSegmentedTabs(
      tabs: kHumidityTimeRanges,
      selectedIndex: _kHumidityRangeOrder.indexOf(_selectedTimeRange),
      onTabSelected: (displayIndex) async {
        final index = _kHumidityRangeOrder[displayIndex];
        setState(() {
          _selectedTimeRange = index;
          _clearStatsForRangeSwitch();
        });
        if (index == 3) {
          await _showCustomRangePicker();
        } else if (index == 2) {
          unawaited(_syncToday());
        } else {
          _loadMinuteChartForRange(index);
        }
      },
    );
  }

  Widget _buildCustomRangeBanner() {
    final c = context.prism;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: c.info.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.info.withValues(alpha: 0.30)),
      ),
      child: Row(
        children: [
          Icon(Icons.schedule, size: 16, color: c.info),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '${_humFormatDateTime(_customStart!)}  →  ${_humFormatDateTime(_customEnd!)}',
              style: TextStyle(
                fontSize: 12.5,
                color: c.info,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Clear custom range',
            visualDensity: VisualDensity.compact,
            onPressed: () {
              setState(() {
                _customStart = null;
                _customEnd = null;
                _selectedTimeRange = 2;
                _clearStatsForRangeSwitch();
              });
            },
            icon: Icon(Icons.close, size: 18, color: c.info),
          ),
        ],
      ),
    );
  }

  void _scrollChartToNow({bool ambient = false}) {
    if (!mounted || _fitTodayToDay) return;
    final c = ambient
        ? _todayTempScrollController
        : _todayChartScrollController;
    if (!c.hasClients) {
      // Chart not mounted yet: allow the next build to try again.
      if (ambient) {
        _hasScrolledTempToNow = false;
      } else {
        _hasScrolledChartToNow = false;
      }
      return;
    }

    final latestPx = _todayLatestPx();
    final viewport = c.position.viewportDimension;
    final target = (latestPx - viewport * 0.6).clamp(
      0.0,
      c.position.maxScrollExtent,
    );
    c.jumpTo(target);
  }

  // Jumps to the latest reading after the next frame has been built.
  void _scrollToNowSoon() {
    final ambient = _selectedHistorySection == 1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollChartToNow(ambient: ambient);
    });
  }

  void _holdAt(
    double dx,
    double width,
    double spanHours,
    List<Map<String, double>> data,
    String valueKey,
    bool ambient,
  ) {
    if (data.isEmpty) return;
    final plotW = width - _kHumFitLeftPad - _kChartRightPad;
    if (plotW <= 0) return;
    final double hour =
        (((dx - _kHumFitLeftPad) / plotW).clamp(0.0, 1.0) * spanHours)
            .toDouble();
    var best = data.first;
    for (final p in data) {
      if ((p['x']! - hour).abs() < (best['x']! - hour).abs()) best = p;
    }
    setState(() {
      _holdAmbient = ambient;
      _holdX = best['x'];
      _holdValue = best[valueKey];
    });
  }

  void _endHold() {
    if (_holdX == null) return;
    setState(() {
      _holdX = null;
      _holdValue = null;
    });
  }

  // Air temperature points of the active data (only those that have one).
  List<Map<String, double>> get _ambientChartData => [
    for (final p in _activeChartData)
      if (p['ambient'] != null) {'x': p['x']!, 'ambient': p['ambient']!},
  ];

  // One graph card. [ambient] draws the air temperature (°C) instead of
  // the humidity (%). Both graphs cover the same time range and scroll
  // together (see _linkScroll).
  Widget _buildChart(bool isDark, {bool ambient = false}) {
    final bool isTodayTab = _selectedTimeRange == 2;
    final bool isCustomTab =
        _selectedTimeRange == 0 ||
        _selectedTimeRange == 1 ||
        (_selectedTimeRange == 3 && _customStart != null && _customEnd != null);
    final DateTimeRange? chartRange = _humResolveTimeRange(
      _selectedTimeRange,
      _customStart,
      _customEnd,
    );

    final data = ambient ? _ambientChartData : _activeChartData;
    final valueKey = ambient ? 'ambient' : 'humidity';
    final lineColor = ambient
        ? _ambientLineColor(isDark)
        : _humLineColor(isDark);
    // Week / Month / Custom of 6 h or more: whole range fits the screen.
    double chartSpanHours = 0;
    if (isCustomTab && chartRange != null) {
      final cap = DateTime.now();
      final ce = chartRange.end.isAfter(cap) ? cap : chartRange.end;
      chartSpanHours = ce.difference(chartRange.start).inSeconds / 3600.0;
    }

    final bool isFitTab = isCustomTab;
    final bool zoom = ambient ? _zoomAmbient : _zoomHumidity;
    final yMin = zoom ? (ambient ? 10.0 : 40.0) : 0.0;
    final yMax = ambient ? (zoom ? 40.0 : _kHumAmbientAxisMax) : 100.0;
    final yStep = ambient ? 5.0 : 10.0;
    final unit = ambient ? '°C' : '%';
    final todayController = ambient
        ? _todayTempScrollController
        : _todayChartScrollController;
    final customController = ambient
        ? _customTempScrollController
        : _customChartScrollController;

    final bool isBusy =
        _isLoading || (_selectedTimeRange != 2 && _minuteCustomLoading);

    // The scroll view is destroyed in these cases, so the next time the Today
    // chart appears it must jump to the latest reading again. Each sensor
    // section keeps its own scroll position and first-scroll flag.
    if (!isTodayTab || _fitTodayToDay || isBusy || data.isEmpty) {
      if (ambient) {
        _hasScrolledTempToNow = false;
      } else {
        _hasScrolledChartToNow = false;
      }
    }

    Widget chartBody;
    if (isBusy) {
      chartBody = const Center(child: CircularProgressIndicator());
    } else if (data.isEmpty) {
      chartBody = PrismEmptyState(
        icon: _selectedTimeRange == 2
            ? Icons.sensors
            : (_rangeLoadFailed ? Icons.cloud_off : Icons.bar_chart),
        title: _selectedTimeRange == 2
            ? 'Waiting for live readings…'
            : _rangeLoadFailed
            ? 'Could not load this range'
            : _rangeHasGaps
            ? 'Hourly history unavailable'
            : 'No data for this range',
        message: _selectedTimeRange == 2
            ? 'Readings will appear here as soon as they arrive.'
            : _rangeLoadFailed
            ? 'Check your connection, then try loading this range again.'
            : null,
        actionLabel: _selectedTimeRange != 2 && _rangeLoadFailed
            ? 'Retry'
            : null,
        onAction: _selectedTimeRange != 2 && _rangeLoadFailed
            ? () => _loadMinuteChartForRange(_selectedTimeRange)
            : null,
      );
    } else if (isTodayTab && _fitTodayToDay) {
      // Preserve the full midnight-to-midnight timeline, including gaps.
      chartBody = LayoutBuilder(
        builder: (context, c) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _holdAt(
            d.localPosition.dx,
            c.maxWidth,
            24,
            data,
            valueKey,
            ambient,
          ),
          onDoubleTap: _endHold,
          onHorizontalDragStart: (d) => _holdAt(
            d.localPosition.dx,
            c.maxWidth,
            24,
            data,
            valueKey,
            ambient,
          ),
          onHorizontalDragUpdate: (d) => _holdAt(
            d.localPosition.dx,
            c.maxWidth,
            24,
            data,
            valueKey,
            ambient,
          ),
          onLongPressStart: (d) => _holdAt(
            d.localPosition.dx,
            c.maxWidth,
            24,
            data,
            valueKey,
            ambient,
          ),
          onLongPressMoveUpdate: (d) => _holdAt(
            d.localPosition.dx,
            c.maxWidth,
            24,
            data,
            valueKey,
            ambient,
          ),
          onLongPressEnd: (_) => _endHold(),
          onLongPressCancel: _endHold,
          child: ClipRect(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _HumidityChartPainter(
                  data: List.from(data),
                  isDark: isDark,
                  color: lineColor,
                  valueKey: valueKey,
                  yMin: yMin,
                  yMax: yMax,
                  yStep: yStep,
                  unit: unit,
                  xDomainMin: 0,
                  xDomainMax: 24,
                  fitMode: true,
                  holdX: _holdAmbient == ambient ? _holdX : null,
                  holdValue: _holdAmbient == ambient ? _holdValue : null,
                  gapHours: _kHumGapHours,
                  gapBlankHours: double.infinity,
                ),
                child: const SizedBox(height: 320, width: double.infinity),
              ),
            ),
          ),
        ),
      );
    } else if (isTodayTab) {
      // Center the view on the current time once per load, so opening
      // the tab shows "now" instead of midnight — swipe left to page
      // back through the rest of the day.
      final needsInitialScroll = ambient
          ? !_hasScrolledTempToNow
          : !_hasScrolledChartToNow;
      if (needsInitialScroll) {
        if (ambient) {
          _hasScrolledTempToNow = true;
        } else {
          _hasScrolledChartToNow = true;
        }
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _scrollChartToNow(ambient: ambient),
        );
      }
      final endHours = _todayEndHours();
      final todayGaps = _humFindGaps(
        data,
        gap: _kHumGapHours,
        tailStart: (data.length - _kHumTail).clamp(0, data.length),
      );
      final endMapped = _humCompressX(endHours, todayGaps, _kHumBlankHours);
      final todayWidth = _todayCanvasWidth(endMapped);

      chartBody = Stack(
        children: [
          ClipRect(
            child: SingleChildScrollView(
              controller: todayController,
              scrollDirection: Axis.horizontal,
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _HumidityChartPainter(
                    data: List.from(data),
                    isDark: isDark,
                    color: lineColor,
                    valueKey: valueKey,
                    yMin: yMin,
                    yMax: yMax,
                    yStep: yStep,
                    unit: unit,
                    xDomainMin: 0,
                    xDomainMax: endHours, // 12:00 AM -> now
                    showYAxisLabels: false,
                    rawTailCount: 360, // last hour, every reading
                    dotTailCount: 360, // a dot on each of them
                    gapHours: _kHumGapHours,
                    gapBlankHours: _kHumBlankHours,
                  ),
                  child: SizedBox(height: 320, width: todayWidth),
                ),
              ),
            ),
          ),
          // Fixed overlay so the axis labels stay visible on the left edge
          // of the card while the chart itself scrolls.
          Positioned.fill(
            child: _buildFixedYAxisLabels(
              isDark,
              yMax,
              yStep,
              unit,
              yMin: yMin,
            ),
          ),
        ],
      );
    } else if (isFitTab) {
      // Whole range on one screen. Hold the graph to see an hour.
      final spanHours = chartSpanHours;
      chartBody = LayoutBuilder(
        builder: (context, c) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _holdAt(
            d.localPosition.dx,
            c.maxWidth,
            spanHours,
            data,
            valueKey,
            ambient,
          ),
          onDoubleTap: _endHold,
          onHorizontalDragStart: (d) => _holdAt(
            d.localPosition.dx,
            c.maxWidth,
            spanHours,
            data,
            valueKey,
            ambient,
          ),
          onHorizontalDragUpdate: (d) => _holdAt(
            d.localPosition.dx,
            c.maxWidth,
            spanHours,
            data,
            valueKey,
            ambient,
          ),
          onLongPressStart: (d) => _holdAt(
            d.localPosition.dx,
            c.maxWidth,
            spanHours,
            data,
            valueKey,
            ambient,
          ),
          onLongPressMoveUpdate: (d) => _holdAt(
            d.localPosition.dx,
            c.maxWidth,
            spanHours,
            data,
            valueKey,
            ambient,
          ),
          onLongPressEnd: (_) => _endHold(),
          onLongPressCancel: _endHold,
          child: ClipRect(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _HumidityChartPainter(
                  data: List.from(data),
                  isDark: isDark,
                  color: lineColor,
                  valueKey: valueKey,
                  yMin: yMin,
                  yMax: yMax,
                  yStep: yStep,
                  unit: unit,
                  xDomainMin: 0,
                  xDomainMax: spanHours,
                  rangeStart: chartRange!.start,
                  showYAxisLabels: true,
                  fitMode: true,
                  holdX: _holdAmbient == ambient ? _holdX : null,
                  holdValue: _holdAmbient == ambient ? _holdValue : null,
                  gapHours: spanHours >= _kHumHourlyMinSpanHours
                      ? 2.0 + 1 / 60
                      : 1.0 + 1 / 60,
                  gapBlankHours: double.infinity,
                ),
                child: const SizedBox(height: 320, width: double.infinity),
              ),
            ),
          ),
        ),
      );
    } else if (isCustomTab) {
      final nowCap = DateTime.now();
      final chartEnd = chartRange!.end.isAfter(nowCap)
          ? nowCap
          : chartRange.end;
      final spanHours = chartEnd.difference(chartRange.start).inMinutes / 60.0;

      const double pxPerHour = 90.0;
      final minWidth = MediaQuery.of(context).size.width - 56;
      final customWidth = (spanHours * pxPerHour + 90.0)
          .clamp(minWidth < 1300.0 ? 1300.0 : minWidth, double.infinity)
          .toDouble();
      chartBody = Stack(
        children: [
          ClipRect(
            child: SingleChildScrollView(
              controller: customController,
              scrollDirection: Axis.horizontal,
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _HumidityChartPainter(
                    data: List.from(data),
                    isDark: isDark,
                    color: lineColor,
                    valueKey: valueKey,
                    yMax: yMax,
                    yStep: yStep,
                    unit: unit,
                    xDomainMin: 0,
                    xDomainMax: spanHours,
                    rangeStart: chartRange.start,
                    showYAxisLabels: false,
                    gapHours: spanHours >= _kHumHourlyMinSpanHours
                        ? 1.6
                        : ((spanHours / 300 * 2.5) < 25 / 3600.0
                              ? 25 / 3600.0
                              : spanHours / 300 * 2.5),
                    gapBlankHours: double.infinity,
                  ),
                  child: SizedBox(height: 320, width: customWidth),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: _buildFixedYAxisLabels(isDark, yMax, yStep, unit),
          ),
        ],
      );
    } else {
      chartBody = ClipRect(
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _HumidityChartPainter(
              data: List.from(data),
              isDark: isDark,
              color: lineColor,
              valueKey: valueKey,
              yMax: yMax,
              yStep: yStep,
              unit: unit,
            ),
            child: const SizedBox(height: 320, width: double.infinity),
          ),
        ),
      );
    }

    final c = context.prism;
    final focusLabel = ambient ? 'Focus 10–40 °C' : 'Focus 40–100%';
    final preferredRange = monitoringPreferredRangeText(
      ambient
          ? MonitoringThresholds.airTempLow
          : MonitoringThresholds.humidityLow,
      ambient
          ? MonitoringThresholds.airTempHigh
          : MonitoringThresholds.humidityHigh,
      unit,
    );
    return PrismCard(
      accent: lineColor,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: lineColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  ambient
                      ? Icons.thermostat_outlined
                      : Icons.water_drop_outlined,
                  color: lineColor,
                  size: 18,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  ambient
                      ? 'Air Temperature – DHT22 (°C)'
                      : 'Air Humidity – DHT22 (%)',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PrismText.cardTitle.copyWith(color: c.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: lineColor.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(color: lineColor.withValues(alpha: 0.7)),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Preferred range $preferredRange',
                  style: PrismText.bodySmall.copyWith(
                    color: c.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if ((isTodayTab || isFitTab) && !isBusy && data.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilterChip(
                  label: Text(
                    zoom ? 'Show full range' : focusLabel,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  selectedColor: c.infoContainer,
                  checkmarkColor: c.info,
                  avatar: Icon(
                    zoom ? Icons.zoom_out : Icons.zoom_in,
                    size: 16,
                    color: zoom ? c.info : c.textSecondary,
                  ),
                  selected: zoom,
                  onSelected: (_) => setState(() {
                    if (ambient) {
                      _zoomAmbient = !_zoomAmbient;
                    } else {
                      _zoomHumidity = !_zoomHumidity;
                    }
                  }),
                ),
                if (isTodayTab)
                  FilterChip(
                    label: const Text(
                      'Show full day',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    selectedColor: c.infoContainer,
                    checkmarkColor: c.info,
                    avatar: Icon(
                      Icons.fit_screen,
                      size: 16,
                      color: _fitTodayToDay ? c.info : c.textSecondary,
                    ),
                    selected: _fitTodayToDay,
                    onSelected: (selected) => setState(() {
                      _fitTodayToDay = selected;
                      _hasScrolledChartToNow = false;
                      _hasScrolledTempToNow = false;
                    }),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          SizedBox(height: 320, width: double.infinity, child: chartBody),
          if (!isBusy && data.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.touch_app_outlined,
                    size: 15,
                    color: c.textMuted,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    isTodayTab && !_fitTodayToDay
                        ? 'Swipe left or right to scroll through the day. '
                              'Show full day lets you tap or drag to inspect '
                              'a reading; double-tap to clear.'
                        : 'Tap or drag on the chart to inspect a reading; '
                              'double-tap to clear.',
                    style: PrismText.caption.copyWith(color: c.textMuted),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // Renders the Y-axis labels as a fixed overlay pinned to the left edge of
  // the chart card. Used for the scrolling charts — without this, the
  // labels would scroll away with the rest of the painted content.
  Widget _buildFixedYAxisLabels(
    bool isDark,
    double yMax,
    double yStep,
    String unit, {
    double yMin = 0,
  }) {
    const double topPadding = 8;
    const double bottomPadding = 44;
    const double chartHeight = 320 - topPadding - bottomPadding;
    final c = context.prism;
    final labelStyle = TextStyle(
      color: c.textSecondary,
      fontSize: 12,
      fontWeight: FontWeight.w600,
    );
    final steps = [for (double v = yMin; v <= yMax + 1e-9; v += yStep) v];
    return IgnorePointer(
      child: Stack(
        children: steps.map((v) {
          final y =
              topPadding +
              chartHeight -
              ((v - yMin) / (yMax - yMin)) * chartHeight;
          return Positioned(
            // 0 sits just above the baseline so it never covers the
            // first date/time label
            top: v == yMin ? y - 20 : y - 9,
            left: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color: c.surface.withValues(alpha: 0.88),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text('${v.round()}$unit', style: labelStyle),
            ),
          );
        }).toList(),
      ),
    );
  }

  Color _readingStatusColor(
    double? value, {
    required double low,
    required double high,
    required double elevatedMargin,
    required double criticalMargin,
  }) {
    final c = context.prism;
    if (value == null) return c.textMuted;
    final tone = switch (monitoringSeverityFor(
      value,
      low: low,
      high: high,
      elevatedMargin: elevatedMargin,
      criticalMargin: criticalMargin,
    )) {
      MonitoringSeverity.normal => StatusTone.success,
      MonitoringSeverity.low => StatusTone.info,
      MonitoringSeverity.elevated => StatusTone.warning,
      MonitoringSeverity.critical => StatusTone.danger,
    };
    return c.toneFg(tone);
  }

  Widget _buildHumidityReview(bool isDark) {
    // Recalculate stats from active chart data in real-time
    double? avgLabel;
    double? minLabel;
    double? maxLabel;

    if (_selectedTimeRange == 2) {
      if (_statCount > 0 && !_fullSyncRunning) {
        // Show exactly the value the Dashboard shows. Every reading counted
        // here has already raised it (see _raiseSharedMax).
        final shared =
            SensorMemory.lastHumidityMaxDate == SensorMemory.todayKey()
            ? SensorMemory.lastHumidityMaxToday
            : 0.0;
        maxLabel = shared > 0 ? shared : _statMax;
        minLabel = _statMin;
        avgLabel = _statSum / _statCount;
      }
    } else if (_rangeStatCount > 0) {
      // THIS MONTH / THIS WEEK / CUSTOM
      // Exact statistics from every Firestore reading.
      maxLabel = _rangeStatMax;
      minLabel = _rangeStatMin;
      avgLabel = _rangeStatSum / _rangeStatCount;
    }

    final avgDisplay = avgLabel != null
        ? '${avgLabel.toStringAsFixed(1)}%'
        : '--';
    final minDisplay = minLabel != null
        ? '${minLabel.toStringAsFixed(1)}%'
        : '--';
    final maxDisplay = maxLabel != null
        ? '${maxLabel.toStringAsFixed(1)}%'
        : '--';

    final c = context.prism;
    final humidityColor = c.humidity;

    return PrismCard(
      accent: humidityColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: humidityColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  Icons.water_drop_outlined,
                  color: humidityColor,
                  size: 18,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Air Humidity – DHT22',
                      style: PrismText.cardTitle.copyWith(color: c.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Summary for the selected period',
                      style: PrismText.bodySmall.copyWith(
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          IntrinsicHeight(
            child: Row(
              children: [
                _buildReviewStat('Average', avgDisplay, c.info, isDark),
                VerticalDivider(color: c.border, thickness: 1),
                _buildReviewStat(
                  'Lowest',
                  minDisplay,
                  _readingStatusColor(
                    minLabel,
                    low: MonitoringThresholds.humidityLow,
                    high: MonitoringThresholds.humidityHigh,
                    elevatedMargin: 5,
                    criticalMargin: 10,
                  ),
                  isDark,
                ),
                VerticalDivider(color: c.border, thickness: 1),
                _buildReviewStat(
                  'Highest',
                  maxDisplay,
                  _readingStatusColor(
                    maxLabel,
                    low: MonitoringThresholds.humidityLow,
                    high: MonitoringThresholds.humidityHigh,
                    elevatedMargin: 5,
                    criticalMargin: 10,
                  ),
                  isDark,
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _buildReviewFooter(
            'Air Humidity – DHT22',
            _selectedTimeRange == 2 ? _statCount : _rangeStatCount,
            isDark,
          ),
        ],
      ),
    );
  }

  // e.g. "Air humidity · 1,234 readings": how many readings the stats
  // above come from.
  Widget _buildReviewFooter(String sensor, int readings, bool isDark) {
    final count = readings.toString().replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'),
      (_) => ',',
    );
    return Text(
      '$sensor · $count readings',
      style: PrismText.caption.copyWith(color: _textSecondary(isDark)),
    );
  }

  // Air temperature (DHT22) for the selected range, laid out like the
  // Humidity Review.
  Widget _buildTemperatureReview(bool isDark) {
    double? avgLabel;
    double? minLabel;
    double? maxLabel;

    if (_selectedTimeRange == 2) {
      if (_aStatCount > 0 && !_fullSyncRunning) {
        final shared =
            SensorMemory.lastAirTempMaxDate == SensorMemory.todayKey()
            ? SensorMemory.lastAirTempMaxToday
            : 0.0;
        maxLabel = shared > 0 ? shared : _aStatMax;
        minLabel = _aStatMin;
        avgLabel = _aStatSum / _aStatCount;
      }
    } else if (_rangeAStatCount > 0) {
      maxLabel = _rangeAStatMax;
      minLabel = _rangeAStatMin;
      avgLabel = _rangeAStatSum / _rangeAStatCount;
    }

    String show(double? v) => v != null ? '${v.toStringAsFixed(1)}°C' : '--';
    final c = context.prism;
    final ambientColor = c.airTemp;

    return PrismCard(
      accent: ambientColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: ambientColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  Icons.thermostat_outlined,
                  color: ambientColor,
                  size: 18,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Air Temperature – DHT22',
                      style: PrismText.cardTitle.copyWith(color: c.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Summary for the selected period',
                      style: PrismText.bodySmall.copyWith(
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          IntrinsicHeight(
            child: Row(
              children: [
                _buildReviewStat('Average', show(avgLabel), c.info, isDark),
                VerticalDivider(color: c.border, thickness: 1),
                _buildReviewStat(
                  'Lowest',
                  show(minLabel),
                  _readingStatusColor(
                    minLabel,
                    low: MonitoringThresholds.airTempLow,
                    high: MonitoringThresholds.airTempHigh,
                    elevatedMargin: 3,
                    criticalMargin: 6,
                  ),
                  isDark,
                ),
                VerticalDivider(color: c.border, thickness: 1),
                _buildReviewStat(
                  'Highest',
                  show(maxLabel),
                  _readingStatusColor(
                    maxLabel,
                    low: MonitoringThresholds.airTempLow,
                    high: MonitoringThresholds.airTempHigh,
                    elevatedMargin: 3,
                    criticalMargin: 6,
                  ),
                  isDark,
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _buildReviewFooter(
            'Air Temperature – DHT22',
            _selectedTimeRange == 2 ? _aStatCount : _rangeAStatCount,
            isDark,
          ),
        ],
      ),
    );
  }

  Widget _buildReviewStat(
    String label,
    String value,
    Color valueColor,
    bool isDark,
  ) {
    final c = context.prism;
    return Expanded(
      child: Column(
        children: [
          Text(label, style: PrismText.label.copyWith(color: c.textSecondary)),
          const SizedBox(height: 8),
          Text(
            value,
            style: PrismText.metricValueSmall.copyWith(color: valueColor),
          ),
        ],
      ),
    );
  }
}

// ── Custom Range Bottom Sheet ─────────────────────────────────────────────────

class _HumidityCustomRangeSheet extends StatefulWidget {
  final DateTime? initialStart;
  final DateTime? initialEnd;
  final void Function(DateTime start, DateTime end) onApply;

  const _HumidityCustomRangeSheet({
    required this.onApply,
    this.initialStart,
    this.initialEnd,
  });

  @override
  State<_HumidityCustomRangeSheet> createState() =>
      _HumidityCustomRangeSheetState();
}

class _HumidityCustomRangeSheetState extends State<_HumidityCustomRangeSheet> {
  late DateTime _startDate;
  late TimeOfDay _startTime;
  late DateTime _endDate;
  late TimeOfDay _endTime;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final defaultStart = now.subtract(const Duration(hours: 24));
    final start = _clampToWindow(widget.initialStart ?? defaultStart, now);
    final end = _clampToWindow(widget.initialEnd ?? now, now);
    _startDate = start;
    _startTime = TimeOfDay.fromDateTime(start);
    _endDate = end;
    _endTime = TimeOfDay.fromDateTime(end);
  }

  DateTime get _fullStart => DateTime(
    _startDate.year,
    _startDate.month,
    _startDate.day,
    _startTime.hour,
    _startTime.minute,
  );
  DateTime get _fullEnd => DateTime(
    _endDate.year,
    _endDate.month,
    _endDate.day,
    _endTime.hour,
    _endTime.minute,
  );
  static const int _kMaxCustomDays = 31;

  // Include the whole earliest allowed calendar day.
  DateTime _firstAllowedDate(DateTime now) =>
      DateTime(now.year, now.month, now.day - _kMaxCustomDays);

  DateTime _clampToWindow(DateTime value, DateTime now) {
    final firstDate = _firstAllowedDate(now);
    if (value.isBefore(firstDate)) return firstDate;
    return value.isAfter(now) ? now : value;
  }

  // The end can never be in the future: a later time today means "now".
  DateTime get _effectiveEnd {
    final now = DateTime.now();
    return _fullEnd.isAfter(now) ? now : _fullEnd;
  }

  String? get _error {
    final now = DateTime.now();
    final firstDate = _firstAllowedDate(now);
    if (_fullStart.isBefore(firstDate) || _fullEnd.isBefore(firstDate)) {
      return 'Choose dates within the past $_kMaxCustomDays days.';
    }
    if (_fullStart.isAfter(now)) {
      return 'Start time cannot be in the future.';
    }
    if (!_effectiveEnd.isAfter(_fullStart)) {
      return 'End must be after the start.';
    }
    return null;
  }

  bool get _isValid => _error == null;

  Future<void> _pickDate(bool isStart) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _clampToWindow(isStart ? _startDate : _endDate, now),
      firstDate: _firstAllowedDate(now),
      lastDate: now,
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(colorScheme: Theme.of(ctx).colorScheme),
        child: child!,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => isStart ? _startDate = picked : _endDate = picked);
  }

  Future<void> _pickTime(bool isStart) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: isStart ? _startTime : _endTime,
      initialEntryMode: TimePickerEntryMode.dial,
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: false),
        child: Theme(
          data: Theme.of(ctx).copyWith(colorScheme: Theme.of(ctx).colorScheme),
          child: child!,
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => isStart ? _startTime = picked : _endTime = picked);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        left: 24,
        right: 24,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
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
                color: c.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Icon(Icons.date_range, color: c.info, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Custom date range',
                  style: PrismText.cardTitle.copyWith(
                    fontSize: 17,
                    color: c.textPrimary,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Close',
                onPressed: () => Navigator.pop(context, false),
                icon: Icon(Icons.close, color: c.textSecondary, size: 22),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Select dates within the past 31 days.',
            style: PrismText.bodySmall.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: 16),
          _rowLabel('From'),
          const SizedBox(height: 8),
          Row(
            children: [
              _HumidityDateTimeChip(
                icon: Icons.calendar_today_outlined,
                label: _humFormatDate(_startDate),
                onTap: () => _pickDate(true),
              ),
              const SizedBox(width: 8),
              _HumidityDateTimeChip(
                icon: Icons.access_time,
                label: _humFormatTime(_startTime),
                onTap: () => _pickTime(true),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: Divider(color: c.border)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Icon(Icons.arrow_downward, size: 16, color: c.textMuted),
              ),
              Expanded(child: Divider(color: c.border)),
            ],
          ),
          const SizedBox(height: 12),
          _rowLabel('To'),
          const SizedBox(height: 8),
          Row(
            children: [
              _HumidityDateTimeChip(
                icon: Icons.calendar_today_outlined,
                label: _humFormatDate(_endDate),
                onTap: () => _pickDate(false),
              ),
              const SizedBox(width: 8),
              _HumidityDateTimeChip(
                icon: Icons.access_time,
                label: _humFormatTime(_endTime),
                onTap: () => _pickTime(false),
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(Icons.error_outline, size: 14, color: c.danger),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    _error!,
                    style: TextStyle(color: c.danger, fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: FilledButton(
              onPressed: _isValid
                  ? () {
                      // Recheck if the sheet was left open across midnight.
                      if (!_isValid) {
                        setState(() {});
                        return;
                      }
                      // Returning `true` tells the caller a range was
                      // actually applied, so it should NOT snap back to Today.
                      Navigator.pop(context, true);
                      widget.onApply(_fullStart, _effectiveEnd);
                    }
                  : null,
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text(
                'Apply range',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _rowLabel(String text) {
    final c = context.prism;
    return Text(
      text,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: c.textSecondary,
        letterSpacing: 0.5,
      ),
    );
  }
}

// ── Date/time chip ────────────────────────────────────────────────────────────

class _HumidityDateTimeChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _HumidityDateTimeChip({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Expanded(
      child: Material(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 46),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
            ),
            child: Row(
              children: [
                Icon(icon, size: 16, color: c.info),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HumidityChartPainter extends CustomPainter {
  final List<Map<String, double>> data;
  final bool isDark;
  // When set, the chart uses this fixed x-axis range (0–24 for a full
  // day) instead of stretching whatever data exists to fill the canvas.
  final double? xDomainMin;
  final double? xDomainMax;
  // When the chart is drawn on a wide, horizontally-scrollable canvas
  // (Today tab), the Y-axis labels would scroll off-screen along with
  // the rest of the canvas. In that case we skip drawing them here and
  // render them separately as a fixed overlay instead.
  final bool showYAxisLabels;
  // When set, x-axis labels show real date + time counted from this
  // start, instead of plain hour-of-day labels (Custom tab).
  final DateTime? rangeStart;
  // The newest N points are drawn as-is (no averaging).
  final int rawTailCount;
  // How many of the newest points get their own dot.
  final int dotTailCount;
  // Neighbouring points further apart than this (hours) break the line.
  final double? gapHours;
  // A broken stretch is drawn only this wide (hours), however long it lasted.
  final double? gapBlankHours;
  // Which value of each point is drawn ('humidity' or 'ambient'), its
  // y-axis range, grid step, unit label and line color.
  final String valueKey;
  final double yMin;
  final double yMax;
  final double yStep;
  final String unit;
  final Color color;
  // Week / Month / long Custom: whole range fitted to the screen width.
  final bool fitMode;
  // Held hour: x (hours from range start) and its reading.
  final double? holdX;
  final double? holdValue;

  _HumidityChartPainter({
    required this.data,
    required this.color,
    this.isDark = false,
    this.xDomainMin,
    this.xDomainMax,
    this.showYAxisLabels = true,
    this.rangeStart,
    this.rawTailCount = 0,
    this.dotTailCount = 0,
    this.gapHours,
    this.gapBlankHours,
    this.valueKey = 'humidity',
    this.yMin = 0,
    this.yMax = 100,
    this.yStep = 10,
    this.unit = '%',
    this.fitMode = false,
    this.holdX,
    this.holdValue,
  });

  // Axis values from yMin to yMax, one per grid step.
  List<double> get _ySteps => [
    for (double v = yMin; v <= yMax + 1e-9; v += yStep) v,
  ];

  String _yLabel(double v) =>
      '${v == v.roundToDouble() ? v.round() : v.toStringAsFixed(1)}$unit';

  String _rangeLabel(DateTime dt, bool withTime) {
    final h = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final m = dt.minute.toString().padLeft(2, '0');
    final period = dt.hour < 12 ? 'AM' : 'PM';
    return '$h:$m $period';
  }

  // Label with minutes, e.g. "2PM" or "2:10PM".
  String _timeLabel(double h) {
    final totalMin = (h * 60).round();
    final hour = (totalMin ~/ 60) % 24;
    final min = totalMin % 60;
    final period = hour < 12 ? 'AM' : 'PM';
    final displayHour = hour % 12 == 0 ? 12 : hour % 12;
    return min == 0
        ? '$displayHour$period'
        : '$displayHour:${min.toString().padLeft(2, '0')}$period';
  }

  // Label with seconds, e.g. "4:44:30PM" (fine ticks on the Today chart).
  String _timeLabelSec(double h) {
    final totalSec = (h * 3600).round();
    final hour = (totalSec ~/ 3600) % 24;
    final min = (totalSec % 3600) ~/ 60;
    final sec = totalSec % 60;
    final period = hour < 12 ? 'AM' : 'PM';
    final displayHour = hour % 12 == 0 ? 12 : hour % 12;
    return '$displayHour:${min.toString().padLeft(2, '0')}:'
        '${sec.toString().padLeft(2, '0')}$period';
  }

  // Draws a label slanted about -35 degrees, with its right end at [x],
  // so many close-together labels never overlap.
  void _drawSlantedLabel(
    Canvas canvas,
    String text,
    double x,
    double y,
    TextStyle style,
  ) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(-0.61);
    tp.paint(canvas, Offset(-tp.width, 0));
    canvas.restore();
  }

  List<Map<String, double>> _sampleData(
    List<Map<String, double>> src,
    int maxPts,
    String key,
  ) {
    if (src.length <= maxPts) return src;
    final result = <Map<String, double>>[];
    final step = src.length / maxPts;
    for (int i = 0; i < maxPts; i++) {
      final start = (i * step).floor();
      final end = ((i + 1) * step).floor().clamp(0, src.length);
      if (start >= src.length) break;
      final bucket = src.sublist(start, end);
      final avgVal =
          bucket.map((e) => e[key]!).reduce((a, b) => a + b) / bucket.length;
      final avgX =
          bucket.map((e) => e['x']!).reduce((a, b) => a + b) / bucket.length;
      result.add({'x': avgX, key: avgVal});
    }
    return result;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (data.isEmpty) return;

    final double leftPadding = fitMode ? _kHumFitLeftPad : 36;
    final double bottomPadding = fitMode ? _kHumFitBottomPad : 44;
    const double topPadding = 8;
    const double rightPadding = 8;

    final double chartWidth = size.width - leftPadding - rightPadding;
    final double chartHeight = size.height - bottomPadding - topPadding;
    if (chartWidth <= 0 || chartHeight <= 0) return;

    // Gaps (connection lost) found in the raw data.
    final gapTailStart = data.length - rawTailCount.clamp(0, data.length);
    final gaps = gapHours == null
        ? <_HumGap>[]
        : _humFindGaps(data, gap: gapHours!, tailStart: gapTailStart);
    final blank = gapBlankHours ?? gapHours ?? 0.0;
    double mapH(double h) => _humCompressX(h, gaps, blank);
    bool inGap(double h) =>
        gaps.any((g) => g.end - g.start > blank && h > g.start && h < g.end);
    final double? mappedDomainMax = xDomainMax == null
        ? null
        : mapH(xDomainMax!);

    var sampled = <Map<String, double>>[];
    double getX(double index, int totalPoints) {
      final minX = xDomainMin ?? sampled.first['x']!;
      final span = (mappedDomainMax ?? sampled.last['x']!) - minX;
      if (span <= 0) {
        return leftPadding +
            (index / (totalPoints > 1 ? totalPoints - 1 : 1)) * chartWidth;
      }
      return leftPadding +
          ((mapH(sampled[index.round()]['x']!) - minX) / span) * chartWidth;
    }

    double getY(double value) =>
        topPadding +
        chartHeight -
        ((value.clamp(yMin, yMax) - yMin) / (yMax - yMin)) * chartHeight;

    final gridPaint = Paint()
      ..color = isDark
          ? Colors.white.withValues(alpha: 0.04)
          : Colors.grey.shade100
      ..strokeWidth = 0.8;

    for (final step in _ySteps.skip(1).take(_ySteps.length - 2)) {
      final y = getY(step);
      canvas.drawLine(
        Offset(leftPadding, y),
        Offset(size.width - rightPadding, y),
        gridPaint,
      );
    }

    final baselinePaint = Paint()
      ..color = isDark
          ? Colors.white.withValues(alpha: 0.08)
          : Colors.grey.shade300
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(leftPadding, topPadding + chartHeight),
      Offset(size.width - rightPadding, topPadding + chartHeight),
      baselinePaint,
    );

    if (showYAxisLabels) {
      final labelStyle = TextStyle(
        color: isDark ? Colors.white70 : Colors.grey.shade700,
        fontSize: 12,
      );
      for (final v in _ySteps) {
        final tp = TextPainter(
          text: TextSpan(text: _yLabel(v), style: labelStyle),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(
          canvas,
          Offset(leftPadding - 6 - tp.width, getY(v) - tp.height / 2),
        );
      }
    }

    if (xDomainMin != null && xDomainMax != null) {
      final double domainMin = xDomainMin!;
      final double domainMax = xDomainMax!;
      final double domainSpan = mapH(domainMax) - domainMin;
      if (domainSpan > 0) {
        final vGridPaint = Paint()
          ..color = isDark
              ? Colors.white.withValues(alpha: 0.05)
              : Colors.grey.shade100
          ..strokeWidth = 0.8;
        final hourLabelStyle = TextStyle(
          color: isDark ? Colors.white70 : Colors.grey.shade700,
          fontSize: 12,
        );
        if (rangeStart == null) {
          final pxPerHourToday = chartWidth / domainSpan;
          final bool liveMode = pxPerHourToday >= 8000;

          // Whole-day grid: hourly when the canvas is very wide.
          final double stepH = liveMode
              ? 1.0
              : (pxPerHourToday >= 400 ? 1.0 : 3.0);
          for (double h = domainMin; h <= domainMax + 1e-9; h += stepH) {
            if (inGap(h)) continue;
            final x =
                leftPadding + ((mapH(h) - domainMin) / domainSpan) * chartWidth;
            canvas.drawLine(
              Offset(x, topPadding),
              Offset(x, topPadding + chartHeight),
              vGridPaint,
            );
            if (liveMode) {
              // Slanted like the per-reading labels. Skipped inside the
              // last hour, where the 10-second labels take over.
              final hasTail = rawTailCount > 0 && data.isNotEmpty;
              final tailFromX = hasTail
                  ? data[(data.length - rawTailCount).clamp(
                      0,
                      data.length - 1,
                    )]['x']!
                  : 0.0;
              final tailToX = hasTail ? data.last['x']! : -1.0;
              final insideTail =
                  hasTail && h >= tailFromX - 0.002 && h <= tailToX + 0.002;
              if (!insideTail) {
                _drawSlantedLabel(
                  canvas,
                  _timeLabel(h),
                  x,
                  topPadding + chartHeight + 3,
                  hourLabelStyle,
                );
              }
            } else {
              final tp = TextPainter(
                text: TextSpan(text: _timeLabel(h), style: hourLabelStyle),
                textDirection: TextDirection.ltr,
              )..layout();
              final labelX = (x - tp.width / 2).clamp(
                0.0,
                size.width - tp.width,
              );
              tp.paint(canvas, Offset(labelX, topPadding + chartHeight + 2));
            }
          }
        } else if (fitMode && domainMax < _kHumHourlyMinSpanHours) {
          // New week / new month: under 6 hours, label every few minutes.
          final start = rangeStart!;
          final int stepMin = domainMax <= 0.1
              ? 1
              : (domainMax <= 0.25
                    ? 2
                    : (domainMax <= 0.5
                          ? 5
                          : (domainMax <= 1.5
                                ? 15
                                : (domainMax <= 3 ? 30 : 60))));
          final midnightPaint = Paint()
            ..color = isDark
                ? Colors.white.withValues(alpha: 0.14)
                : Colors.grey.shade300
            ..strokeWidth = 1;
          final dateLabelStyle = TextStyle(
            color: isDark ? Colors.white70 : Colors.grey.shade700,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          );

          var tick = DateTime(
            start.year,
            start.month,
            start.day,
            start.hour,
            (start.minute ~/ stepMin) * stepMin,
          );
          for (; ; tick = tick.add(Duration(minutes: stepMin))) {
            final h = tick.difference(start).inMilliseconds / 3600000.0;
            if (h > domainMax) break;
            if (h < 0) continue;
            final x =
                leftPadding + ((mapH(h) - domainMin) / domainSpan) * chartWidth;
            final isMidnight = tick.hour == 0 && tick.minute == 0;

            canvas.drawLine(
              Offset(x, topPadding),
              Offset(x, topPadding + chartHeight + 4),
              isMidnight ? midnightPaint : vGridPaint,
            );

            final label = isMidnight
                ? '${_kHumDayNames[tick.weekday - 1]} ${tick.day}, 12AM'
                : _timeLabel(tick.hour + tick.minute / 60.0);

            _drawSlantedLabel(
              canvas,
              label,
              x + 3,
              topPadding + chartHeight + 8,
              isMidnight ? dateLabelStyle : hourLabelStyle,
            );
          }
        } else if (fitMode) {
          // Week / Month / long Custom: slanted time labels, date at midnight.
          final start = rangeStart!;
          // Smallest step (6h, then 12h, then whole days) whose labels
          // still fit without touching each other (about 22 px apart).
          final double pxPerHour = chartWidth / domainSpan;
          int stepH = 6;
          if (stepH * pxPerHour < 22) stepH = 12;
          if (stepH * pxPerHour < 22) {
            stepH = 24 * (22 / (24 * pxPerHour)).ceil();
          }
          final midnightPaint = Paint()
            ..color = isDark
                ? Colors.white.withValues(alpha: 0.14)
                : Colors.grey.shade300
            ..strokeWidth = 1;
          final dateLabelStyle = TextStyle(
            color: isDark ? Colors.white70 : Colors.grey.shade700,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          );

          var tick = DateTime(start.year, start.month, start.day);
          for (; ; tick = tick.add(Duration(hours: stepH))) {
            final h = tick.difference(start).inMilliseconds / 3600000.0;
            if (h > domainMax) break;
            if (h < 0) continue;
            final x =
                leftPadding + ((mapH(h) - domainMin) / domainSpan) * chartWidth;
            final isMidnight = tick.hour == 0;

            canvas.drawLine(
              Offset(x, topPadding),
              Offset(x, topPadding + chartHeight + 4),
              isMidnight ? midnightPaint : vGridPaint,
            );

            final String label = stepH >= 24
                ? '${_kHumMonthNames[tick.month - 1]} ${tick.day}'
                : isMidnight
                ? '${_kHumDayNames[tick.weekday - 1]} ${tick.day}, 12AM'
                : _timeLabel(tick.hour.toDouble());

            _drawSlantedLabel(
              canvas,
              label,
              x + 3,
              topPadding + chartHeight + 8,
              (isMidnight || stepH >= 24) ? dateLabelStyle : hourLabelStyle,
            );
          }
        } else {
          // Custom / Week / Month.
          final start = rangeStart!;
          final firstHour = DateTime(
            start.year,
            start.month,
            start.day,
            start.hour,
          );
          final firstTick = firstHour.isBefore(start)
              ? firstHour.add(const Duration(hours: 1))
              : firstHour;
          for (
            DateTime tick = firstTick;
            tick.difference(start).inMilliseconds / 3600000.0 <= domainMax;
            tick = tick.add(const Duration(hours: 1))
          ) {
            final h = tick.difference(start).inMilliseconds / 3600000.0;
            if (inGap(h)) continue;
            final x =
                leftPadding + ((mapH(h) - domainMin) / domainSpan) * chartWidth;
            canvas.drawLine(
              Offset(x, topPadding),
              Offset(x, topPadding + chartHeight),
              vGridPaint,
            );
            final label = _rangeLabel(tick, true);
            final tp = TextPainter(
              text: TextSpan(text: label, style: hourLabelStyle),
              textDirection: TextDirection.ltr,
            )..layout();
            final labelX = (x - tp.width / 2).clamp(0.0, size.width - tp.width);
            tp.paint(canvas, Offset(labelX, topPadding + chartHeight + 2));
          }
        }
      }
    }

    if (data.length < 2) return;

    // Roughly one point per 4px of chart width keeps the line smooth.
    final targetPoints = rangeStart != null
        ? 1200 // Week/Month/Custom already hold at most 300 points
        : (chartWidth / 4).clamp(20, 1200).toInt();
    final tail = rawTailCount.clamp(0, data.length);
    final tailStart = data.length - tail;

    // Split the data into segments wherever there is a gap.
    final gapNew = gapHours ?? double.infinity;
    final gapOld = gapHours == null
        ? double.infinity
        : (gapNew > 45 / 3600.0 ? gapNew : 45 / 3600.0);
    final segments = <List<Map<String, double>>>[];
    var currentSeg = <Map<String, double>>[data.first];
    for (int i = 1; i < data.length; i++) {
      final limit = i >= tailStart ? gapNew : gapOld;
      if (data[i]['x']! - data[i - 1]['x']! > limit) {
        segments.add(currentSeg);
        currentSeg = <Map<String, double>>[];
      }
      currentSeg.add(data[i]);
    }
    segments.add(currentSeg);

    // Sample each segment on its own and remember where each one starts.
    sampled = <Map<String, double>>[];
    final segmentStarts = <int>{};
    int offset = 0;
    for (final seg in segments) {
      final tailFrom = (tailStart - offset).clamp(0, seg.length);
      final segHead = seg.sublist(0, tailFrom);
      final segTail = seg.sublist(tailFrom);
      final t = (targetPoints * seg.length / data.length).round();
      final segTarget = t < 2 ? 2 : t;

      segmentStarts.add(sampled.length);
      sampled.addAll([
        ..._sampleData(segHead, segTarget, valueKey),
        ...segTail,
      ]);
      offset += seg.length;
    }
    final totalPoints = sampled.length;

    final fillPath = Path();
    final linePath = Path();
    final baseY = topPadding + chartHeight;

    void closeFill(int lastIndex) {
      fillPath.lineTo(getX(lastIndex.toDouble(), totalPoints), baseY);
      fillPath.close();
    }

    for (int i = 0; i < sampled.length; i++) {
      final x = getX(i.toDouble(), totalPoints);
      final y = getY(sampled[i][valueKey]!);
      if (x.isNaN || y.isNaN) continue;

      if (segmentStarts.contains(i)) {
        // New segment: close the previous area and start fresh, so
        // nothing is drawn across the gap.
        if (i > 0) closeFill(i - 1);
        fillPath.moveTo(x, baseY);
        fillPath.lineTo(x, y);
        linePath.moveTo(x, y);
      } else {
        fillPath.lineTo(x, y);
        linePath.lineTo(x, y);
      }
    }
    closeFill(sampled.length - 1);

    final lineColor = color;

    // Gradient fill
    canvas.drawPath(
      fillPath,
      Paint()
        ..shader =
            LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                lineColor.withValues(alpha: 0.25),
                lineColor.withValues(alpha: 0.0),
              ],
            ).createShader(
              Rect.fromLTWH(leftPadding, topPadding, chartWidth, chartHeight),
            )
        ..style = PaintingStyle.fill,
    );

    if (rangeStart != null && sampled.isNotEmpty) {
      final bandPaint = Paint()
        ..color = lineColor.withValues(alpha: 0.15)
        ..style = PaintingStyle.fill;
      int s = 0;
      while (s < sampled.length) {
        int e = s + 1;
        while (e < sampled.length && !segmentStarts.contains(e)) {
          e++;
        }
        final band = Path();
        for (int i = s; i < e; i++) {
          final bx = getX(i.toDouble(), totalPoints);
          final by = getY(sampled[i]['max'] ?? sampled[i][valueKey]!);
          if (i == s) {
            band.moveTo(bx, by);
          } else {
            band.lineTo(bx, by);
          }
        }
        for (int i = e - 1; i >= s; i--) {
          band.lineTo(
            getX(i.toDouble(), totalPoints),
            getY(sampled[i]['min'] ?? sampled[i][valueKey]!),
          );
        }
        band.close();
        canvas.drawPath(band, bandPaint);
        s = e;
      }
    }

    canvas.drawPath(
      linePath,
      Paint()
        ..color = lineColor
        ..strokeWidth = 2.4
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    // Dots: show every point when there are few of them; otherwise show
    // the recent raw readings with a tick + time label under each one.
    final dotOuterPaint = Paint()..color = lineColor;
    final dotInnerPaint = Paint()..color = Colors.white;

    // Recent raw readings shown on the Today graph.
    final dots = dotTailCount.clamp(0, tail);

    // Draw a time label below EVERY recent 10-second reading.
    final readingLabelStyle = TextStyle(
      color: isDark ? Colors.white70 : Colors.grey.shade700,
      fontSize: 12,
    );

    if (dots > 0) {
      for (int i = sampled.length - dots; i < sampled.length; i++) {
        final tx = getX(i.toDouble(), totalPoints);
        if (tx.isNaN) continue;

        canvas.drawLine(
          Offset(tx, topPadding + chartHeight),
          Offset(tx, topPadding + chartHeight + 3),
          baselinePaint,
        );

        _drawSlantedLabel(
          canvas,
          _timeLabelSec(sampled[i]['x']!),
          tx,
          topPadding + chartHeight + 3,
          readingLabelStyle,
        );
      }
    }

    // Draw the dots.
    if (sampled.length <= 20) {
      for (int i = 0; i < sampled.length; i++) {
        final dx = getX(i.toDouble(), totalPoints);
        final dy = getY(sampled[i][valueKey]!);

        if (dx.isNaN || dy.isNaN) continue;

        canvas.drawCircle(Offset(dx, dy), 3.0, dotOuterPaint);

        canvas.drawCircle(Offset(dx, dy), 1.4, dotInnerPaint);
      }
    } else {
      for (int i = sampled.length - dots; i < sampled.length - 1; i++) {
        final ddx = getX(i.toDouble(), totalPoints);
        final ddy = getY(sampled[i][valueKey]!);

        if (ddx.isNaN || ddy.isNaN) continue;

        canvas.drawCircle(Offset(ddx, ddy), 4.0, dotOuterPaint);

        canvas.drawCircle(Offset(ddx, ddy), 1.9, dotInnerPaint);
      }

      // Highlight newest reading.
      final lastIdx = sampled.length - 1;
      final dx = getX(lastIdx.toDouble(), totalPoints);
      final dy = getY(sampled[lastIdx][valueKey]!);

      if (!dx.isNaN && !dy.isNaN) {
        canvas.drawCircle(
          Offset(dx, dy),
          11.0,
          Paint()..color = lineColor.withValues(alpha: 0.2),
        );

        canvas.drawCircle(Offset(dx, dy), 6.5, dotOuterPaint);

        canvas.drawCircle(Offset(dx, dy), 3.0, dotInnerPaint);
      }
    }

    // Hold-to-inspect (fit mode): highlight the hour, show time + reading.
    if (fitMode &&
        holdX != null &&
        holdValue != null &&
        rangeStart != null &&
        xDomainMax != null) {
      final dMin = xDomainMin ?? 0.0;
      final dSpan = mapH(xDomainMax!) - dMin;
      if (dSpan > 0) {
        final hx = leftPadding + ((mapH(holdX!) - dMin) / dSpan) * chartWidth;
        final hy = getY(holdValue!);
        const colW = 3.0;

        canvas.drawRect(
          Rect.fromLTRB(
            hx - colW / 2,
            topPadding,
            hx + colW / 2,
            topPadding + chartHeight,
          ),
          Paint()..color = lineColor.withValues(alpha: 0.18),
        );
        canvas.drawLine(
          Offset(hx, topPadding),
          Offset(hx, topPadding + chartHeight),
          Paint()
            ..color = isDark ? Colors.white54 : Colors.black38
            ..strokeWidth = 1,
        );
        canvas.drawCircle(Offset(hx, hy), 6, Paint()..color = Colors.white);
        canvas.drawCircle(Offset(hx, hy), 4, dotOuterPaint);

        final t = rangeStart!.add(
          Duration(milliseconds: (holdX! * 3600000).round()),
        );
        final tp1 = TextPainter(
          text: TextSpan(
            text: _humHourRangeLabel(t),
            style: TextStyle(
              fontSize: 11,
              color: isDark ? Colors.white70 : Colors.grey.shade600,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final tp2 = TextPainter(
          text: TextSpan(
            text: '${holdValue!.toStringAsFixed(1)}$unit',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: isDark ? Colors.white : const Color(0xFF1B3A4B),
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();

        final bw = (tp1.width > tp2.width ? tp1.width : tp2.width) + 20;
        const bh = 44.0;
        final bx = (hx - bw / 2)
            .clamp(leftPadding, size.width - rightPadding - bw)
            .toDouble();
        final by = topPadding + 2;

        final rrect = RRect.fromRectAndRadius(
          Rect.fromLTWH(bx, by, bw, bh),
          const Radius.circular(8),
        );
        canvas.drawRRect(
          rrect,
          Paint()..color = isDark ? const Color(0xFF2A2A2A) : Colors.white,
        );
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = isDark ? Colors.white24 : Colors.grey.shade300
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
        tp1.paint(canvas, Offset(bx + 10, by + 7));
        tp2.paint(canvas, Offset(bx + 10, by + 23));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HumidityChartPainter old) => true;
}
