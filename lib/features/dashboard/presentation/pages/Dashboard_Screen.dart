import 'package:prism_app/core/services/account_cache_policy.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';
import 'package:prism_app/core/widgets/snackbar.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import '../../../../core/widgets/app_top_bar.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../../../../core/widgets/text.dart';
import '../../../auth/presentation/cubits/profile_cubit.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:prism_app/features/monitoring/data/sensor_database.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_thresholds.dart';
import '../../../../core/services/ml_service.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:prism_app/features/monitoring/data/today_max_service.dart';
import 'package:prism_app/features/sprinkler/data/sprinkler_repository.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_confirmation.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_control_card.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_controller.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_recommendation_card.dart';

// Fallback only. LiveSensorService updates this from the ESP32's own "ip" field.
String esp32Ip = "192.168.1.8";

final sprinklerNotifier = ValueNotifier<bool>(false);
final tempMaxTodayNotifier = ValueNotifier<double>(0);
final humidityMaxTodayNotifier = ValueNotifier<double>(0);
final airTempMaxTodayNotifier = ValueNotifier<double>(0);

// Stores the time when the sprinkler was last toggled.
// Shared with Temperature and Humidity monitoring screens.
DateTime? sprinklerToggledAt;

// True only while the ESP32 (schedule start/end, auto-off) is changing the
// sprinkler state, as opposed to the user tapping the button.
bool sprinklerChangeIsRemote = false;

// ─────────────────────────────────────────────
// Hour-boundary helper — used by Dashboard, Temperature, and Humidity to
// decide when their hourly-aggregate chart caches need to be refreshed.
// The ESP32 only writes one new document to temperature_hourly /
// humidity_hourly per hour, so there is no value in re-querying more
// often than that. Each screen stores the "hour key" it last loaded data
// for, and only re-queries Firestore once the current hour key has moved
// past that — whether because the screen reopened later, or because a
// Timer.periodic(1 hour) tick fired while it stayed open.
// ─────────────────────────────────────────────
String currentHourKey() {
  final n = DateTime.now();
  return "${n.year}-${n.month.toString().padLeft(2, '0')}-"
      "${n.day.toString().padLeft(2, '0')}-${n.hour.toString().padLeft(2, '0')}";
}

// ─────────────────────────────────────────────
// LiveSensorService — SINGLE shared poller for live sensor data.
//
// Monitoring screens share a LAN poller and a cloud fallback at /live_sensor/latest.
// ─────────────────────────────────────────────

class _LiveLifecycle with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      LiveSensorService.pause();
    } else if (state == AppLifecycleState.resumed) {
      LiveSensorService.resume();
    }
  }
}

class LiveSensorService {
  static String? manualSprinklerActivationError() {
    final data = latestData.value;
    final waterLevel = data?['waterPct'];
    if (sensorStatus.value != 'Sensor Online' ||
        data?['waterValid'] == false ||
        waterLevel is! num ||
        !waterLevel.isFinite) {
      return 'Water level is unavailable. Check the sensor connection and try again.';
    }
    if (waterLevel <= 15) {
      return 'Water level is low (15% or less). Refill the tank before turning on the sprinkler.';
    }
    return null;
  }

  static Timer? _timer;
  static final _liveRef = sensorDatabase.ref('live_sensor/latest');
  static StreamSubscription<DatabaseEvent>? _liveSub;
  static StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  static bool _started = false;
  static bool _paused = false;
  static final _LiveLifecycle _lifecycle = _LiveLifecycle();

  // Require 2 consecutive failed checks before showing Sensor Offline.
  static const int _maxConsecutiveFailures = 2;
  static int _consecutiveFailures = 0;

  /// Maximum age of the server receipt time for a cloud reading.
  static const int _oneShotGetFreshnessLimitSeconds = 30;

  /// Wall-clock time this phone last actually received a reading.
  static DateTime? _lastUpdateReceivedAt;

  /// When the ESP32 last answered on the local network.
  static DateTime? _lastLanOkAt;

  /// True while the phone is on the same WiFi as the ESP32, so data can be
  /// read from it directly instead of from Realtime Database.
  static bool get isOnLan =>
      _lastLanOkAt != null &&
      DateTime.now().difference(_lastLanOkAt!).inSeconds <= 30;

  /// When the Realtime Database listener last delivered a fresh snapshot. While this
  /// is recent, polls skip the one-shot GET.
  static DateTime? _lastListenerEventAt;

  /// ESP32 pushes every 10s; allows for one push of upload latency.
  static const int _listenerFreshSeconds = 20;

  /// Latest raw sensor JSON, however it was sourced (LAN or Realtime Database).
  /// Screens listen to this directly via ValueListenableBuilder.
  static final ValueNotifier<Map<String, dynamic>?> latestData = ValueNotifier(
    null,
  );
  static final ValueNotifier<String> connectionStatus = ValueNotifier<String>(
    "Connecting...",
  );
  static final ValueNotifier<String> sensorStatus = ValueNotifier<String>(
    "Sensor Offline",
  );

  /// True while the first sensor check after startup/account switch is still
  /// in progress. Keeps the UI on "Connecting…" instead of flashing
  /// "Sensor Offline" before the first poll has had a chance to finish.
  static final ValueNotifier<bool> sensorConnecting = ValueNotifier<bool>(true);

  // Advice uses only fresh controller telemetry. The existing button notifier
  // also reflects requested commands and must not be used as confirmation.
  static final recommendationTelemetry = ValueNotifier<SprinklerTelemetry?>(
    null,
  );
  static String? _recommendationUid;

  static SprinklerTelemetry? readRecommendationTelemetry() =>
      !_paused &&
          _recommendationUid == AccountCachePolicy.currentUid &&
          sensorStatus.value == 'Sensor Online'
      ? recommendationTelemetry.value
      : null;

  /// Call once, guarded, from DashboardScreen.initState().
  static void start() {
    if (_started) return;
    _started = true;
    sensorConnecting.value = true;

    sensorStatus.addListener(
      () => debugPrint(
        '[LiveSensorService] >>> BADGE sensor = ${sensorStatus.value}',
      ),
    );
    connectionStatus.addListener(
      () => debugPrint(
        '[LiveSensorService] >>> BADGE connection = ${connectionStatus.value}',
      ),
    );

    Connectivity().checkConnectivity().then((results) {
      final hasNet = results.any((r) => r != ConnectivityResult.none);
      connectionStatus.value = hasNet ? "Live" : "Connecting...";
    });

    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      final hasNet = results.any((r) => r != ConnectivityResult.none);
      if (!hasNet) {
        // Don't flip to offline here directly — connectivity_plus can
        // report a transient "no network" blip for a second or two during
        // normal WiFi roaming/DHCP renewal even though the connection is
        // actually fine, and that used to instantly flash the status red
        // with zero grace period, bypassing the staleness window
        // everything else respects. Let _checkStaleness() (driven by the
        // 5s poll timer) be the single source of truth for the offline
        // label — it already accounts for genuinely lost connectivity.
      } else {
        // Net just came back — try a poll immediately instead of waiting
        // for the next tick, so the UI recovers fast.
        _poll();
      }
    });

    WidgetsBinding.instance.addObserver(_lifecycle);
    _poll();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _poll());
  }

  /// App went to the background: stop polling and close the listeners.
  static void pause() {
    _paused = true;
    _timer?.cancel();
    _timer = null;
    _liveSub?.cancel();
    _liveSub = null;
    _lastListenerEventAt = null;
    _sprinklerCmdSub?.cancel();
    _sprinklerCmdSub = null;
  }

  /// App is back in the foreground: start again right away.
  static void resume() {
    _paused = false;
    if (!_started || _timer != null) return;
    _poll();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _poll());
  }

  /// Manual pull-to-refresh: runs one poll now without changing the regular
  /// polling timer or clearing the last known readings.
  static Future<void> refreshNow() async {
    await _poll();
  }

  /// Guards against overlapping polls — the LAN request (2s timeout) plus a
  /// possible reachability check (DNS lookup, up to a few seconds) can take
  /// longer than the 5s timer interval, so without this a second _poll()
  /// could start while the first is still resolving and race it.
  static bool _polling = false;

  static int? _dataAgeSeconds(Map<String, dynamic>? data) {
    final receivedAt = data?['receivedAt'];
    if (receivedAt is! int) return null;
    final age = DateTime.now().millisecondsSinceEpoch - receivedAt;
    return age < -5000 ? null : age ~/ 1000;
  }

  static Future<void> _poll() async {
    if (_paused) return;
    _attachSprinklerCommandListener();
    if (_polling) return;
    _polling = true;
    try {
      await _pollOnce();
    } finally {
      _polling = false;
    }
  }

  static Future<void> _pollOnce() async {
    final requestUid = AccountCachePolicy.currentUid;
    // Check real internet reachability IN PARALLEL with the LAN attempt,
    // instead of only after LAN + Realtime Database both fail. Updates the badge
    // almost immediately instead of waiting behind ~8s of other timeouts.
    final internetCheckFuture = _hasRealInternet();
    final sw = Stopwatch()..start();
    debugPrint(
      '[LiveSensorService] ── poll start ── '
      '${DateTime.now().toIso8601String()} | '
      'fails=$_consecutiveFailures/$_maxConsecutiveFailures | '
      'lastReading=${_lastUpdateReceivedAt == null ? "never" : "${DateTime.now().difference(_lastUpdateReceivedAt!).inSeconds}s ago"}',
    );

    Map<String, dynamic>? data;

    // 1. LAN first — fastest path, zero Realtime Database read cost.
    try {
      final response = await http
          .get(Uri.parse('http://$esp32Ip/sensor'))
          .timeout(const Duration(seconds: 2));
      if (response.statusCode == 200) {
        data = jsonDecode(response.body) as Map<String, dynamic>;
      } else {
        debugPrint(
          '[LiveSensorService] LAN poll got HTTP ${response.statusCode}',
        );
      }
    } catch (e) {
      // not on home network, or ESP32 unreachable — fall through
      debugPrint('[LiveSensorService] LAN poll failed: $e');
    }

    if (requestUid != AccountCachePolicy.currentUid) return;
    unawaited(
      internetCheckFuture.then((hasNet) {
        if (requestUid != AccountCachePolicy.currentUid) return;
        if (connectionStatus.value != "Live") {
          connectionStatus.value = hasNet ? "Live" : "No Connection";
          SensorMemory.lastConnectionStatus = connectionStatus.value;
        }
      }),
    );

    if (data != null) {
      debugPrint(
        '[LiveSensorService] LAN poll OK (${sw.elapsedMilliseconds} ms)',
      );
      connectionStatus.value = "Live";
      _lastLanOkAt = DateTime.now();
      _markOnline(data, fromLan: true);
      // Detach from the cloud while LAN readings are available.
      await _detachCloudFallback();
      return;
    }

    // Listener is already delivering fresh pushes — a one-shot GET would
    // just pay a second read for the same document.
    if (_liveSub != null &&
        _lastListenerEventAt != null &&
        DateTime.now().difference(_lastListenerEventAt!).inSeconds <=
            _listenerFreshSeconds) {
      debugPrint(
        '[LiveSensorService] Realtime Database listener fresh — skipping GET',
      );
      return;
    }

    // A get and the first listener event can both return an old reading.
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || user.uid != requestUid) return;
    try {
      final token = await user.getIdTokenResult();
      if (_paused || user.uid != AccountCachePolicy.currentUid) return;
      if (token.claims?['farm'] != true) {
        await _detachCloudFallback();
        await _checkStaleness();
        return;
      }
      _attachCloudFallbackIfNeeded();
      final value = AccountCachePolicy.allowsUid(user.uid)
          ? (await _liveRef.get().timeout(const Duration(seconds: 3))).value
          : await getSensorDataFromServer('live_sensor/latest');
      if (_paused || user.uid != AccountCachePolicy.currentUid) return;
      final d = value is Map ? Map<String, dynamic>.from(value) : null;
      final ageSeconds = _dataAgeSeconds(d);
      if (d != null &&
          ageSeconds != null &&
          ageSeconds <= _oneShotGetFreshnessLimitSeconds) {
        debugPrint(
          '[LiveSensorService] Realtime Database one-shot GET OK (age ${ageSeconds}s)',
        );
        _markOnline(d);
        return;
      } else if (d != null && ageSeconds != null) {
        // Doc has a valid timestamp but is older than the limit, so the
        // ESP32 has stopped pushing. Mark offline immediately instead of
        // waiting for the failure counter.
        debugPrint(
          '[LiveSensorService] stale doc (age ${ageSeconds}s) — '
          'ESP32 not pushing, marking Offline',
        );
        final hasNet = await _hasRealInternet();
        connectionStatus.value = hasNet ? "Live" : "No Connection";
        sensorConnecting.value = false;
        sensorStatus.value = "Sensor Offline";
        SensorMemory.lastConnectionStatus = connectionStatus.value;
        SensorMemory.lastSensorStatus = "Sensor Offline";
        return;
      } else if (d != null) {
        // ageSeconds == null (invalid server receipt time): age unknown, so
        // fall through to the failure counter below.
        debugPrint(
          '[LiveSensorService] doc has unusable timestamp — treating as no data',
        );
      }
    } catch (e) {
      debugPrint(
        '[LiveSensorService] Realtime Database one-shot GET failed: $e',
      );
    }

    if (_paused || user.uid != AccountCachePolicy.currentUid) return;
    await _checkStaleness();
  }

  static Future<void> _detachCloudFallback() async {
    if (_liveSub == null) return;
    debugPrint(
      '[LiveSensorService] LAN reachable — detaching Realtime Database listener',
    );
    await _liveSub?.cancel();
    _liveSub = null;
    _lastListenerEventAt = null;
  }

  static void _attachCloudFallbackIfNeeded() {
    if (_paused || !AccountCachePolicy.canUseCache) return;
    if (_liveSub != null) return;
    debugPrint(
      '[LiveSensorService] attaching Realtime Database fallback listener',
    );
    final uid = FirebaseAuth.instance.currentUser?.uid;
    _liveSub = _liveRef.onValue.listen(
      (event) {
        if (_paused ||
            uid == null ||
            FirebaseAuth.instance.currentUser?.uid != uid)
          return;
        final value = event.snapshot.value;
        if (value is! Map) return;
        final data = Map<String, dynamic>.from(value);
        final ageSeconds = _dataAgeSeconds(data);
        if (ageSeconds == null ||
            ageSeconds > _oneShotGetFreshnessLimitSeconds) {
          debugPrint(
            '[LiveSensorService] Realtime Database snapshot stale (age ${ageSeconds}s) — ignoring',
          );
          return;
        }
        debugPrint(
          '[LiveSensorService] Realtime Database snapshot received (age ${ageSeconds}s)',
        );
        _lastListenerEventAt = DateTime.now();
        _markOnline(data);
      },
      onError: (e) {
        // The next poll can reattach a failed listener.
        debugPrint('[LiveSensorService] Realtime Database listener error: $e');
        _liveSub = null;
      },
      onDone: () {
        debugPrint('[LiveSensorService] Realtime Database listener closed');
        _liveSub = null;
      },
    );
  }

  /// Only call this once a reading is already known to be live: a LAN
  /// response is live by construction (a dead ESP32 wouldn't answer at
  /// all), while Realtime Database-sourced data must first pass the
  /// [_dataAgeSeconds] freshness check at the call site.
  static void _markOnline(
    Map<String, dynamic> data, {
    bool fromLan = false,
    bool forRecommendation = true,
  }) {
    // Any successful reading immediately resets failed attempts.
    _consecutiveFailures = 0;

    // Follow the ESP32 if the router gave it a new address.
    final ip = data['ip'];
    if (ip is String && ip.isNotEmpty && ip != esp32Ip) {
      debugPrint('[LiveSensorService] ESP32 IP updated: $esp32Ip -> $ip');
      esp32Ip = ip;
    }

    _lastUpdateReceivedAt = DateTime.now();
    connectionStatus.value = "Live";
    sensorConnecting.value = false;
    sensorStatus.value = "Sensor Online";
    if (forRecommendation) {
      _recommendationUid = AccountCachePolicy.currentUid;
      recommendationTelemetry.value = decodeTelemetry(
        data,
        receivedAt: _lastUpdateReceivedAt!.toUtc(),
        online: true,
        fromLan: fromLan,
      );
    }
    latestData.value = data; // listeners see "Online"

    SensorMemory.lastConnectionStatus = "Live";
    SensorMemory.lastSensorStatus = "Sensor Online";

    debugPrint('[LiveSensorService] Sensor Online — failure counter reset');
  }

  /// Handles a failed sensor check.
  /// The sensor is marked Offline only after [_maxConsecutiveFailures]
  /// consecutive failed checks (currently 2).
  static Future<void> _checkStaleness() async {
    final hasNet = await _hasRealInternet();

    connectionStatus.value = hasNet ? "Live" : "No Connection";
    SensorMemory.lastConnectionStatus = connectionStatus.value;

    _consecutiveFailures++;

    debugPrint(
      '[LiveSensorService] Failed sensor check: '
      '$_consecutiveFailures/$_maxConsecutiveFailures',
    );

    // Do not immediately mark the sensor offline.
    if (_consecutiveFailures < _maxConsecutiveFailures) {
      return;
    }

    sensorConnecting.value = false;
    sensorStatus.value = "Sensor Offline";
    SensorMemory.lastSensorStatus = "Sensor Offline";

    debugPrint(
      '[LiveSensorService] Sensor Offline after '
      '$_consecutiveFailures consecutive failed checks',
    );

    // Allow Realtime Database listener to reconnect on the next poll.
    if (hasNet) {
      await _liveSub?.cancel();
      _liveSub = null;
    }
  }

  // ── Real-time sprinkler ON/OFF from the ESP32 ──
  static StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>?
  _sprinklerCmdSub;
  static bool _sprinklerCmdFirstEvent = true;

  static void _attachSprinklerCommandListener() {
    if (_paused) return;
    if (_sprinklerCmdSub != null) return;
    _sprinklerCmdFirstEvent = true;
    _sprinklerCmdSub = FirebaseFirestore.instance
        .collection('sprinkler_command')
        .doc('pending')
        .snapshotsForAccount()
        .listen(
          (snap) {
            // First event is only the stored value, not a new change.
            if (_sprinklerCmdFirstEvent) {
              _sprinklerCmdFirstEvent = false;
              return;
            }
            // Our own button tap: the screens already update themselves.
            if (snap.metadata.hasPendingWrites) return;

            final state = snap.data()?['state'] as String?;
            if (state == null) return;
            final isOn = state == 'on';
            if (isOn == sprinklerNotifier.value) return;

            debugPrint(
              '[LiveSensorService] sprinkler changed by ESP32 -> $state',
            );
            // Stops stale sensor readings from flipping the button back.
            sprinklerToggledAt = DateTime.now();
            sprinklerChangeIsRemote = true;
            sprinklerNotifier.value = isOn; // listeners run right here
            sprinklerChangeIsRemote = false;
          },
          onError: (e) {
            debugPrint('[LiveSensorService] sprinkler listener error: $e');
            _sprinklerCmdSub = null; // re-attached on the next poll
          },
          onDone: () => _sprinklerCmdSub = null,
        );
  }

  static Future<bool> _hasRealInternet() async {
    try {
      final results = await Connectivity().checkConnectivity();
      if (results.every((r) => r == ConnectivityResult.none)) return false;
      final lookup = await InternetAddress.lookup(
        'google.com',
      ).timeout(const Duration(seconds: 3));
      return lookup.isNotEmpty && lookup.first.rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Only call this if the whole app is tearing down — screens should NOT
  /// call this in their own dispose(), since other screens may still need
  /// the service running.
  static void stop() {
    _timer?.cancel();
    _timer = null;
    _liveSub?.cancel();
    _liveSub = null;
    _connectivitySub?.cancel();
    _connectivitySub = null;
    _sprinklerCmdSub?.cancel();
    _sprinklerCmdSub = null;
    WidgetsBinding.instance.removeObserver(_lifecycle);
    _started = false;
    _paused = false;
    sensorConnecting.value = true;
    _recommendationUid = null;
    recommendationTelemetry.value = null;
  }
}

class VaxScheduleMemory {
  static String medName = "--";
  static String dateLabel = "--";
  static bool loaded = false;
}

// ─────────────────────────────────────────────
// SprinklerMemory — persists across navigation and app restarts via Firestore
// ─────────────────────────────────────────────
class SprinklerMemory {
  static String lastActivated = "--";
  static String date = "--";
  static String duration = "--";
  static String status = "OFF";
  static DateTime? activatedAt;

  static Future<void> save() async {
    try {
      await FirebaseFirestore.instance
          .collection('sprinkler_state')
          .doc('latest')
          .set({
            if (activatedAt != null) 'lastActivated': lastActivated,
            if (activatedAt != null) 'date': date,
            'duration': duration,
            'status': status,
            if (activatedAt != null)
              'lastStartedAt': Timestamp.fromDate(activatedAt!),
            'activatedAt': activatedAt != null
                ? Timestamp.fromDate(activatedAt!)
                : null,
          }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('Error saving sprinkler state: $e');
    }
  }

  static Future<void> load() async {
    try {
      DocumentSnapshot? doc;
      try {
        doc = await FirebaseFirestore.instance
            .collection('sprinkler_state')
            .doc('latest')
            .getForAccount(const GetOptions(source: Source.cache));
      } catch (_) {
        doc = null;
      }
      if (doc == null || !doc.exists) {
        try {
          doc = await FirebaseFirestore.instance
              .collection('sprinkler_state')
              .doc('latest')
              .getForAccount(const GetOptions(source: Source.server))
              .timeout(const Duration(seconds: 4));
        } catch (_) {
          doc = null;
        }
      }
      if (doc != null && doc.exists) {
        final data = doc.data() as Map<String, dynamic>;
        lastActivated = data['lastActivated'] as String? ?? '--';
        date = data['date'] as String? ?? '--';
        duration = data['duration'] as String? ?? '--';
        status = data['status'] as String? ?? 'OFF';
        final at = data['activatedAt'];
        activatedAt = at != null ? (at as Timestamp).toDate() : null;
      }
    } catch (e) {
      debugPrint('Error loading sprinkler state: $e');
    }
  }
}

class SensorMemory {
  static String? _cacheOwner;
  static void prepareCache() {
    final uid = AccountCachePolicy.currentUid;
    final accountChanged = _cacheOwner != uid;
    if (!accountChanged && AccountCachePolicy.canUseCache) return;
    _cacheOwner = uid;
    lastTemp = 0;
    lastHumidity = 0;
    lastTempMaxToday = 0;
    lastTempMaxDate = "--";
    lastHumidityMaxToday = 0;
    lastHumidityMaxDate = "--";
    lastAirTempMaxToday = 0;
    lastAirTempMaxDate = "--";
    lastPigStatus = "--";
    lastConnectionStatus = "Connecting...";
    lastSensorStatus = "Sensor Offline";
    lastGraphSpots = [];
    graphLoaded = false;
    lastGraphHourKey = "";
    lastTempChartData = [];
    tempChartLoaded = false;
    lastTempChartDate = "";
    lastTempChartHourKey = "";
    lastHumidityChartData = [];
    humidityChartLoaded = false;
    lastHumidityChartDate = "";
    lastHumidityChartHourKey = "";
    _loaded = false;
    _lastSavedJson = '';
    _lastSaveAt = DateTime.fromMillisecondsSinceEpoch(0);
    lastTempDisplayMax = null;
    lastTempDisplayMin = null;
    lastTempDisplayAvg = null;
    lastTempSessionMax = null;
    lastTempSessionMin = null;
    lastHumidityDisplayMax = null;
    lastHumidityDisplayMin = null;
    lastHumidityDisplayAvg = null;
    lastHumiditySessionMax = null;
    lastHumiditySessionMin = null;
    VaxScheduleMemory.medName = '--';
    VaxScheduleMemory.dateLabel = '--';
    VaxScheduleMemory.loaded = false;
    SprinklerMemory.lastActivated = '--';
    SprinklerMemory.date = '--';
    SprinklerMemory.duration = '--';
    SprinklerMemory.status = 'OFF';
    SprinklerMemory.activatedAt = null;
    tempMaxTodayNotifier.value = 0;
    humidityMaxTodayNotifier.value = 0;
    airTempMaxTodayNotifier.value = 0;
    if (accountChanged) {
      LiveSensorService.stop();
      LiveSensorService.latestData.value = null;
      LiveSensorService.sensorStatus.value = 'Sensor Offline';
      LiveSensorService.connectionStatus.value = 'Connecting...';
      sprinklerNotifier.value = false;
    }
  }

  static double lastTemp = 0;
  static double lastHumidity = 0;
  static double lastTempMaxToday = 0;
  static String lastTempMaxDate = "--";
  static double lastHumidityMaxToday = 0;
  static String lastHumidityMaxDate = "--";
  static double lastAirTempMaxToday = 0;
  static String lastAirTempMaxDate = "--";
  static String lastPigStatus = "--";
  static String lastConnectionStatus = "Connecting...";
  static String lastSensorStatus = "Sensor Offline";
  static List<FlSpot> lastGraphSpots = [];
  static bool graphLoaded = false;
  static String lastGraphHourKey = "";

  static List<Map<String, double>> lastTempChartData = [];
  static bool tempChartLoaded = false;
  static String lastTempChartDate = "";
  static String lastTempChartHourKey = "";
  static double? lastTempDisplayMax;
  static double? lastTempDisplayMin;
  static double? lastTempDisplayAvg;
  static double? lastTempSessionMax;
  static double? lastTempSessionMin;

  static List<Map<String, double>> lastHumidityChartData = [];
  static bool humidityChartLoaded = false;
  static String lastHumidityChartDate = "";
  static String lastHumidityChartHourKey = "";
  static double? lastHumidityDisplayMax;
  static double? lastHumidityDisplayMin;
  static double? lastHumidityDisplayAvg;
  static double? lastHumiditySessionMax;
  static double? lastHumiditySessionMin;

  static void setTempMaxToday(double v) {
    lastTempMaxToday = v;
    tempMaxTodayNotifier.value = v;
  }

  static void setHumidityMaxToday(double v) {
    lastHumidityMaxToday = v;
    humidityMaxTodayNotifier.value = v;
  }

  static void setAirTempMaxToday(double v) {
    lastAirTempMaxToday = v;
    airTempMaxTodayNotifier.value = v;
  }

  static String todayKey() {
    final n = DateTime.now();
    return "${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}";
  }

  static void resetIfNewDay() {
    final today = todayKey();
    if (lastTempMaxDate != today) {
      setTempMaxToday(0);
      lastTempMaxDate = today;
    }
    if (lastHumidityMaxDate != today) {
      setHumidityMaxToday(0);
      lastHumidityMaxDate = today;
    }
    if (lastAirTempMaxDate != today) {
      setAirTempMaxToday(0);
      lastAirTempMaxDate = today;
    }
    if (lastTempChartDate != today && lastTempChartDate.isNotEmpty) {
      lastTempChartData = [];
      tempChartLoaded = false;
      lastTempChartDate = today;
      lastTempDisplayMax = null;
      lastTempDisplayMin = null;
      lastTempDisplayAvg = null;
      lastTempSessionMax = null;
      lastTempSessionMin = null;
    }
    if (lastHumidityChartDate != today && lastHumidityChartDate.isNotEmpty) {
      lastHumidityChartData = [];
      humidityChartLoaded = false;
      lastHumidityChartDate = today;
      lastHumidityDisplayMax = null;
      lastHumidityDisplayMin = null;
      lastHumidityDisplayAvg = null;
      lastHumiditySessionMax = null;
      lastHumiditySessionMin = null;
    }
  }

  static DateTime _lastSaveAt = DateTime.fromMillisecondsSinceEpoch(0);
  static String _lastSavedJson = '';

  static Future<void> save({
    Duration minInterval = const Duration(seconds: 60),
  }) async {
    if (!AccountCachePolicy.canUseCache) return;
    final nowT = DateTime.now();
    if (nowT.difference(_lastSaveAt) < minInterval) return;
    final payload = {
      'lastTemp': lastTemp,
      'lastHumidity': lastHumidity,
      'tempMaxToday': lastTempMaxToday,
      'tempMaxDate': lastTempMaxDate,
      'humidityMaxToday': lastHumidityMaxToday,
      'humidityMaxDate': lastHumidityMaxDate,
      'airTempMaxToday': lastAirTempMaxToday,
      'airTempMaxDate': lastAirTempMaxDate,
      'lastPigStatus': lastPigStatus,
    };
    // Every write counts toward Firestore's daily write limit, which the
    // ESP32 already uses most of, so skip writes that change nothing.
    final json = jsonEncode(payload);
    if (json == _lastSavedJson) return;
    _lastSaveAt = nowT;
    try {
      await FirebaseFirestore.instance
          .collection('sensor_memory')
          .doc('latest')
          .set(payload);
      _lastSavedJson = json;
    } catch (e) {
      debugPrint('Error saving sensor memory: $e');
    }
  }

  static bool _loaded = false;

  // Seeds the values from the last session. Runs once per app launch: the
  // Dashboard remounts on every tab switch, and re-loading the (often
  // older, cached) document each time used to overwrite the correct max
  // that the Temperature/Humidity screens had just set.
  static Future<void> load() async {
    if (!AccountCachePolicy.canUseCache || _loaded) return;
    try {
      DocumentSnapshot? doc;
      try {
        doc = await FirebaseFirestore.instance
            .collection('sensor_memory')
            .doc('latest')
            .getForAccount(const GetOptions(source: Source.cache));
      } catch (_) {
        doc = null;
      }
      if (doc == null || !doc.exists) {
        try {
          doc = await FirebaseFirestore.instance
              .collection('sensor_memory')
              .doc('latest')
              .getForAccount(const GetOptions(source: Source.server));
        } catch (_) {
          doc = null;
        }
      }
      if (doc != null && doc.exists) {
        final data = doc.data() as Map<String, dynamic>;
        if (lastTemp <= 0) {
          lastTemp = (data['lastTemp'] as num?)?.toDouble() ?? 0;
        }
        if (lastHumidity <= 0) {
          lastHumidity = (data['lastHumidity'] as num?)?.toDouble() ?? 0;
        }
        lastPigStatus = data['lastPigStatus'] as String? ?? '--';

        // Only a value from today counts, and it may raise today's max but
        // never lower one this session already knows.
        resetIfNewDay();
        final today = todayKey();
        final savedTemp = (data['tempMaxToday'] as num?)?.toDouble() ?? 0;
        if (data['tempMaxDate'] == today && savedTemp > lastTempMaxToday) {
          lastTempMaxDate = today;
          setTempMaxToday(savedTemp);
        }
        final savedHum = (data['humidityMaxToday'] as num?)?.toDouble() ?? 0;
        if (data['humidityMaxDate'] == today &&
            savedHum > lastHumidityMaxToday) {
          lastHumidityMaxDate = today;
          setHumidityMaxToday(savedHum);
        }
        final savedAir = (data['airTempMaxToday'] as num?)?.toDouble() ?? 0;
        if (data['airTempMaxDate'] == today && savedAir > lastAirTempMaxToday) {
          lastAirTempMaxDate = today;
          setAirTempMaxToday(savedAir);
        }
      }
      _loaded = true;
    } catch (e) {
      debugPrint('Error loading sensor memory: $e');
    }
  }
}

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({
    super.key,
    this.sprinklerController,
    this.onOpenMonitoring,
    this.onOpenHumidityMonitoring,
  });

  final SprinklerController? sprinklerController;

  /// Opens the Monitoring tab. Wired by [AppNav] so key reading cards on the
  /// Dashboard can take the user straight to their details.
  final VoidCallback? onOpenMonitoring;

  /// Opens the Humidity view inside Monitoring. Falls back to
  /// [onOpenMonitoring] when not provided.
  final VoidCallback? onOpenHumidityMonitoring;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class ThermalMapPainter extends CustomPainter {
  final List<double> pixels;
  final double minTemp;
  final double maxTemp;

  ThermalMapPainter({
    required this.pixels,
    required this.minTemp,
    required this.maxTemp,
  });

  // ------------------------------------------------------------
  // Thermal color mapping
  //
  // Blue → Cyan → Green → Yellow → Red
  // ------------------------------------------------------------
  Color _thermalColor(double temp) {
    if (!temp.isFinite || temp <= 0) {
      return Colors.black;
    }

    final range = maxTemp - minTemp;

    final normalized = range <= 0
        ? 0.5
        : ((temp - minTemp) / range).clamp(0.0, 1.0);

    const stops = <Color>[
      Colors.blue,
      Colors.cyan,
      Colors.green,
      Colors.yellow,
      Colors.red,
    ];

    final scaled = normalized * (stops.length - 1);

    int index = scaled.floor();

    if (index < 0) {
      index = 0;
    }

    if (index >= stops.length - 1) {
      index = stops.length - 2;
    }

    final localT = scaled - index;

    return Color.lerp(stops[index], stops[index + 1], localT) ?? stops[index];
  }

  // ------------------------------------------------------------
  // Bilinear interpolation
  //
  // Converts the original 8×8 AMG8833 data into a much denser
  // thermal visualization.
  // ------------------------------------------------------------
  double _interpolate(double x, double y) {
    // x and y represent positions inside the original 8×8 grid.

    final x0 = x.floor().clamp(0, 7);
    final x1 = (x0 + 1).clamp(0, 7);

    final y0 = y.floor().clamp(0, 7);
    final y1 = (y0 + 1).clamp(0, 7);

    final dx = x - x0;
    final dy = y - y0;

    final q11 = pixels[y0 * 8 + x0];
    final q21 = pixels[y0 * 8 + x1];
    final q12 = pixels[y1 * 8 + x0];
    final q22 = pixels[y1 * 8 + x1];

    final top = q11 + (q21 - q11) * dx;
    final bottom = q12 + (q22 - q12) * dx;

    return top + (bottom - top) * dy;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (pixels.length != 64) {
      return;
    }

    // ----------------------------------------------------------
    // Number of visual cells.
    //
    // IMPORTANT:
    // AMG8833 still physically has only 8×8 measurements.
    //
    // 64×64 is ONLY the rendered/interpolated visualization.
    // ----------------------------------------------------------
    const int renderSize = 64;

    final cellWidth = size.width / renderSize;
    final cellHeight = size.height / renderSize;

    final paint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = false;

    // ----------------------------------------------------------
    // Render interpolated thermal values.
    // ----------------------------------------------------------
    for (int row = 0; row < renderSize; row++) {
      for (int col = 0; col < renderSize; col++) {
        // Convert the 64×64 display coordinate back into
        // the original 8×8 sensor coordinate system.
        final sensorX = (col / (renderSize - 1)) * 7.0;

        final sensorY = (row / (renderSize - 1)) * 7.0;

        final temperature = _interpolate(sensorX, sensorY);

        paint.color = _thermalColor(temperature);

        final left = col * cellWidth;
        final top = row * cellHeight;

        canvas.drawRect(
          Rect.fromLTWH(left, top, cellWidth + 0.5, cellHeight + 0.5),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant ThermalMapPainter oldDelegate) {
    return oldDelegate.pixels != pixels ||
        oldDelegate.minTemp != minTemp ||
        oldDelegate.maxTemp != maxTemp;
  }
}

class _DashboardScreenState extends State<DashboardScreen> {
  bool _isLoading = true;
  DateTime? _lastUpdated;

  late String _vaxMedName;
  late String _vaxDateLabel;

  // _tempMax and _humidityLive intentionally start at 0 and are NEVER
  // restored from cache — they must come from a live ESP32 response.
  double _tempMax = 0;
  String _tempStatus = "Normal";
  double _waterPct = 0;
  String _waterStatus = "Unknown";
  double _lastKnownTemp = 0;
  double _lastKnownHumidity = 0;
  bool _isSprinklerLoading = false;
  double _tempMaxToday = 0;
  double _humidityMaxToday = 0;
  double _airTempMaxToday = 0;
  double _humidityLive = 0;
  double _airTempLive = 0;

  // AMG8833 thermal heatmap — 64 pixels (8x8)
  List<double> _thermalPixels = List.filled(64, 0.0);

  String _lastActivated = "--";
  String _date = "--";
  DateTime? _lastActivationAt;
  String _duration = "--";

  // ML — start with empty state; card is hidden until sensor is live
  String _mlCondition = "";
  List<String> _mlRecommendations = [];
  bool _mlLoading = false;
  double? _mlForecast15;
  double? _mlForecast30;
  bool _mlSyntheticOnly = false;
  String _mlDisclaimer = "";

  Timer? _hourlyRefreshTimer;

  DateTime? _sprinklerActivatedAt;
  Timer? _durationTimer;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>?
  _sprinklerStateSubscription;
  bool _sprinklerMemoryLoaded = false;
  bool _sprinklerJustToggled = false;
  // ignore: unused_field, prefer_final_fields
  double _lastMlTemp = 0;
  // ignore: unused_field, prefer_final_fields
  double _lastMlHumidity = 0;
  // ignore: unused_field
  DateTime? _lastMlRun;
  late bool _localIsActivated;

  @override
  void initState() {
    super.initState();

    SensorMemory.prepareCache();
    _vaxMedName = VaxScheduleMemory.medName;
    _vaxDateLabel = VaxScheduleMemory.dateLabel;

    // Starts the single shared LAN-first/Firestore-fallback poller.
    // Guarded internally — safe to call even if Dashboard remounts.
    LiveSensorService.start();

    // Read initial values from global notifiers — no props needed
    _localIsActivated = sprinklerNotifier.value;
    _tempMaxToday = tempMaxTodayNotifier.value;
    _humidityMaxToday = humidityMaxTodayNotifier.value;
    _airTempMaxToday = airTempMaxTodayNotifier.value;

    context.read<ProfileCubit>().loadUserData();

    sprinklerNotifier.addListener(_onSprinklerNotifierChanged);
    tempMaxTodayNotifier.addListener(_onTempMaxNotifierChanged);
    humidityMaxTodayNotifier.addListener(_onHumidityMaxNotifierChanged);
    airTempMaxTodayNotifier.addListener(_onAirTempMaxNotifierChanged);

    // Listen to the shared service instead of polling ourselves.
    LiveSensorService.latestData.addListener(_onLiveDataChanged);
    LiveSensorService.connectionStatus.addListener(_onConnectionStatusChanged);
    LiveSensorService.sensorStatus.addListener(_onSensorStatusChanged);
    LiveSensorService.sensorConnecting.addListener(_onSensorStatusChanged);

    _sprinklerStateSubscription = FirebaseFirestore.instance
        .doc('sprinkler_state/latest')
        .snapshotsForAccount()
        .listen(
          _onSharedSprinklerState,
          onError: (Object error) {
            debugPrint('Error watching sprinkler state: $error');
          },
        );
    _initializeData();
  }

  void _onSharedSprinklerState(
    DocumentSnapshot<Map<String, dynamic>> snapshot,
  ) {
    final data = snapshot.data();
    if (!mounted || data == null) return;
    final activeAt = (data['activatedAt'] as Timestamp?)?.toDate();
    final startedAt =
        activeAt ?? (data['lastStartedAt'] as Timestamp?)?.toDate();
    final previous = _lastActivationAt;
    if (startedAt != null &&
        previous != null &&
        startedAt.millisecondsSinceEpoch ~/ 1000 <
            previous.millisecondsSinceEpoch ~/ 1000) {
      return;
    }
    setState(() {
      _sprinklerMemoryLoaded = true;
      _lastActivationAt = startedAt ?? previous;
      _lastActivated = data['lastActivated'] as String? ?? _lastActivated;
      _date = data['date'] as String? ?? _date;
      _duration = data['duration'] as String? ?? _duration;
      if (activeAt != null && data['status'] == 'ON') {
        if (_sprinklerActivatedAt != activeAt) _startDurationTimer(activeAt);
      } else {
        _stopDurationTimer();
      }
    });
  }

  @override
  void dispose() {
    _sprinklerStateSubscription?.cancel();
    _durationTimer?.cancel();
    _hourlyRefreshTimer?.cancel();
    sprinklerNotifier.removeListener(_onSprinklerNotifierChanged);
    tempMaxTodayNotifier.removeListener(_onTempMaxNotifierChanged);
    humidityMaxTodayNotifier.removeListener(_onHumidityMaxNotifierChanged);
    airTempMaxTodayNotifier.removeListener(_onAirTempMaxNotifierChanged);
    LiveSensorService.latestData.removeListener(_onLiveDataChanged);
    LiveSensorService.connectionStatus.removeListener(
      _onConnectionStatusChanged,
    );
    LiveSensorService.sensorStatus.removeListener(_onSensorStatusChanged);
    LiveSensorService.sensorConnecting.removeListener(_onSensorStatusChanged);
    // NOTE: we do NOT call LiveSensorService.stop() here — Temperature and
    // Humidity screens may still be alive and depend on it continuing to run.
    super.dispose();
  }

  // ── Shared service listeners ─────────────────

  void _onConnectionStatusChanged() {
    if (!mounted) return;
    setState(
      () {},
    ); // _buildHeader reads LiveSensorService.connectionStatus.value directly
  }

  void _onSensorStatusChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onLiveDataChanged() {
    if (!mounted) return;
    final data = LiveSensorService.latestData.value;
    if (data == null) return;

    debugPrint(
      '[Dashboard] new reading -> hum=${data['ambientHumidity']} | '
      'pig=${data['pigBodyTemp']} | air=${data['ambientTemp']} | water=${data['waterPct']}% '
      '(${data['waterStatus']}) | sprinkler=${data['sprinkler']}',
    );

    final espSprinkler = data['sprinkler'] as bool?;
    final recentlyToggled =
        sprinklerToggledAt != null &&
        DateTime.now().difference(sprinklerToggledAt!) <
            const Duration(seconds: 25);
    if (espSprinkler != null &&
        !recentlyToggled &&
        !_sprinklerJustToggled &&
        espSprinkler != sprinklerNotifier.value) {
      sprinklerNotifier.value = espSprinkler;
    }

    setState(() {
      final tempValid = data['pigBodyTempValid'] as bool? ?? true;
      final newTempLive = tempValid
          ? (data['pigBodyTemp'] as num?)?.toDouble()
          : null;

      if (newTempLive != null && newTempLive > 0 && newTempLive <= 80) {
        _tempMax = newTempLive;
        _lastKnownTemp = _tempMax;
        SensorMemory.lastTemp = _tempMax;
        SensorMemory.resetIfNewDay();
        if (newTempLive > SensorMemory.lastTempMaxToday) {
          SensorMemory.setTempMaxToday(newTempLive);
          SensorMemory.save();
        }
        _tempMaxToday = SensorMemory.lastTempMaxToday;
      }

      final humValid = data['ambientHumidityValid'] as bool? ?? true;
      final newHumidity = humValid
          ? (data['ambientHumidity'] as num?)?.toDouble()
          : null;
      if (newHumidity != null && newHumidity > 0 && newHumidity <= 100) {
        _humidityLive = newHumidity;
        _lastKnownHumidity = newHumidity;
        SensorMemory.lastHumidity = newHumidity;
        SensorMemory.resetIfNewDay();
        if (newHumidity > SensorMemory.lastHumidityMaxToday) {
          SensorMemory.setHumidityMaxToday(newHumidity);
          SensorMemory.save();
        }
        _humidityMaxToday = SensorMemory.lastHumidityMaxToday;
      }

      final airValid = data['ambientTempValid'] as bool? ?? true;
      final newAirTemp = airValid
          ? (data['ambientTemp'] as num?)?.toDouble()
          : null;
      if (newAirTemp != null && newAirTemp > 0 && newAirTemp <= 80) {
        _airTempLive = newAirTemp;
        SensorMemory.resetIfNewDay();
        if (newAirTemp > SensorMemory.lastAirTempMaxToday) {
          SensorMemory.setAirTempMaxToday(newAirTemp);
          SensorMemory.save();
        }
        _airTempMaxToday = SensorMemory.lastAirTempMaxToday;
      }

      _tempStatus = data['pigBodyTempStatus'] as String? ?? _tempStatus;

      if (!_sprinklerJustToggled) {
        _localIsActivated = sprinklerNotifier.value;
      }

      final activationEpoch = data['lastSprinklerActivationEpoch'];
      if (activationEpoch is int && activationEpoch > 0) {
        final activatedAt = DateTime.fromMillisecondsSinceEpoch(
          activationEpoch * 1000,
        );
        final previous = _lastActivationAt;
        if (previous == null || activatedAt.isAfter(previous)) {
          _lastActivationAt = activatedAt;
        }
      }

      if (!_sprinklerMemoryLoaded && _lastActivated == "--") {
        _lastActivated = data['lastActivated'] as String? ?? _lastActivated;
      }
      if (!_sprinklerMemoryLoaded && _date == "--") {
        _date = data['date'] as String? ?? _date;
      }
      if (_duration == "--" && _lastActivated == "--") {
        _duration = data['duration'] as String? ?? _duration;
      }

      // Last-known values only seed the screen on the next launch, so they
      // are persisted rarely. New maximums above still save within 60s.
      if ((newTempLive != null && newTempLive > 0) ||
          (newHumidity != null && newHumidity > 0) ||
          (newAirTemp != null && newAirTemp > 0)) {
        SensorMemory.save(minInterval: const Duration(minutes: 10));
      }

      final newWaterPct = (data['waterPct'] as num?)?.toDouble();
      if (newWaterPct != null) _waterPct = newWaterPct;
      _waterStatus = data['waterStatus'] as String? ?? _waterStatus;

      // AMG8833 thermal pixels come from the ESP32 /sensor endpoint (LAN) or
      // from live_sensor/latest in Realtime Database (fallback). Only the newest frame
      // is kept; no thermal history is stored.
      final rawThermalPixels = data['thermalPixels'];
      if (rawThermalPixels is List && rawThermalPixels.length == 64) {
        _thermalPixels = rawThermalPixels
            .map((e) => (e as num?)?.toDouble() ?? 0.0)
            .toList();
      }

      _lastUpdated = DateTime.now();
      _isLoading = false;
    });

    if (!_sprinklerJustToggled &&
        !sprinklerNotifier.value &&
        _sprinklerActivatedAt != null) {
      final elapsed = DateTime.now().difference(_sprinklerActivatedAt!);
      if (elapsed.inSeconds > 3) _stopDurationTimer(keepDuration: true);
    }

    if (!_mlLoading &&
        (_lastMlRun == null ||
            DateTime.now().difference(_lastMlRun!) >
                const Duration(minutes: 1))) {
      _lastMlRun = DateTime.now();
      _fetchMLInsights();
    }
  }

  // ── Notifier listeners ──────────────────────

  void _onSprinklerNotifierChanged() {
    if (!mounted) return;
    _sprinklerJustToggled = false;
    final newVal = sprinklerNotifier.value;
    final remote = sprinklerChangeIsRemote; // ESP32 changed it (schedule)

    if (_localIsActivated != newVal) {
      setState(() {
        _localIsActivated = newVal;
        if (!newVal && _sprinklerActivatedAt != null) {
          _stopDurationTimer(keepDuration: true);
          // Observing another device's relay change must not overwrite its run.
        }
      });
    }

    // Schedule just started: fill in the Sprinkler Info card + timer.
    if (remote && newVal && _sprinklerActivatedAt == null) {
      final now = DateTime.now();
      final timeStr = DateFormat('h:mm a').format(now); // e.g. 6:00 PM
      final dateStr = DateFormat('MMM d, yyyy').format(now);

      setState(() {
        _lastActivated = timeStr;
        _date = dateStr;
        _duration = '0s';
      });
      _startDurationTimer(now);
    }
  }

  void _onTempMaxNotifierChanged() {
    if (!mounted) return;
    final v = tempMaxTodayNotifier.value;
    if (v != _tempMaxToday) setState(() => _tempMaxToday = v);
  }

  void _onHumidityMaxNotifierChanged() {
    if (!mounted) return;
    final v = humidityMaxTodayNotifier.value;
    if (v != _humidityMaxToday) setState(() => _humidityMaxToday = v);
  }

  void _onAirTempMaxNotifierChanged() {
    if (!mounted) return;
    final v = airTempMaxTodayNotifier.value;
    if (v != _airTempMaxToday) setState(() => _airTempMaxToday = v);
  }

  void _startDurationTimer(DateTime activatedAt) {
    _durationTimer?.cancel();
    _sprinklerActivatedAt = activatedAt;
    _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final elapsed = DateTime.now().difference(_sprinklerActivatedAt!);
      final mins = elapsed.inMinutes;
      final secs = elapsed.inSeconds % 60;
      final d = mins > 0 ? '${mins}m ${secs}s' : '${secs}s';
      SprinklerMemory.duration = d;
      setState(() => _duration = d);
    });
  }

  void _stopDurationTimer({bool keepDuration = false}) {
    _durationTimer?.cancel();
    _durationTimer = null;
    if (keepDuration && _sprinklerActivatedAt != null) {
      final elapsed = DateTime.now().difference(_sprinklerActivatedAt!);
      final mins = elapsed.inMinutes;
      final secs = elapsed.inSeconds % 60;
      _duration = mins > 0 ? '${mins}m ${secs}s' : '${secs}s';
    }
    _sprinklerActivatedAt = null;
  }

  Future<void> _initializeData() async {
    await SensorMemory.load();
    SensorMemory.resetIfNewDay();

    if (!mounted) return;

    setState(() {
      if (SensorMemory.lastTemp > 0) {
        _lastKnownTemp = SensorMemory.lastTemp;
        _tempMax = SensorMemory.lastTemp;
      }
      if (SensorMemory.lastHumidity > 0) {
        _lastKnownHumidity = SensorMemory.lastHumidity;
        _humidityLive = SensorMemory.lastHumidity;
      }
      _isLoading = false;
      if (SensorMemory.lastTempMaxToday > 0) {
        _tempMaxToday = SensorMemory.lastTempMaxToday;
      }
      if (SensorMemory.lastHumidityMaxToday > 0) {
        _humidityMaxToday = SensorMemory.lastHumidityMaxToday;
      }
      if (SensorMemory.lastAirTempMaxToday > 0) {
        _airTempMaxToday = SensorMemory.lastAirTempMaxToday;
      }
    });

    // Apply whatever the shared service already has, in case it fetched
    // before this screen's listeners were attached.
    if (LiveSensorService.latestData.value != null) {
      _onLiveDataChanged();
    }

    if (!_mlLoading) _fetchMLInsights();
    // _loadGraphData(); // Temperature sensor disabled — nothing to graph.
    _loadNextVaccineSchedule();

    // Today's max comes from the shared sensor_memory/today_max document,
    // which counts each sensor_readings_seconds reading once for all phones.
    TodayMaxService.start();

    // Temperature sensor disabled — no graph to refresh hourly.
  }

  Future<void> _loadNextVaccineSchedule() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    try {
      final now = DateTime.now();
      final startOfToday = DateTime(now.year, now.month, now.day);

      // Same query shape as the Upcoming Schedule screen (and its index):
      // only this user's schedules from today on, earliest first. The
      // userId filter is also required: firestore.rules only allows
      // collection-group reads of the signed-in user's own intakes.
      final snapshot = await FirebaseFirestore.instance
          .collectionGroup('medicine_intakes')
          .where('userId', isEqualTo: uid)
          .where(
            'nextSchedule',
            isGreaterThanOrEqualTo: Timestamp.fromDate(startOfToday),
          )
          .orderBy('nextSchedule')
          .getForAccount();

      DateTime? bestDate;
      String? bestName;

      for (final doc in snapshot.docs) {
        final data = doc.data();
        if (data['category'] != 'Vaccine') continue;
        if (data['status'] == 'Discontinued') continue;
        final ts = data['nextSchedule'];
        if (ts is! Timestamp) continue;
        bestDate = ts.toDate();
        bestName = data['medName'] as String? ?? 'Unknown';
        break; // Sorted ascending, so the first match is the next one.
      }

      if (!mounted) return;
      // "--" when nothing is upcoming, so a passed date (or a previous
      // account's schedule) never lingers on the card.
      final name = bestName ?? '--';
      final label = bestDate != null
          ? DateFormat('MMM d, yyyy').format(bestDate)
          : '--';
      VaxScheduleMemory.medName = name;
      VaxScheduleMemory.dateLabel = label;
      VaxScheduleMemory.loaded = true;
      setState(() {
        _vaxMedName = name;
        _vaxDateLabel = label;
      });
    } catch (e) {
      debugPrint('Error loading vax schedule: $e');
    }
  }

  // ── ML insights ──────────────────────────────

  // Badge text for forecast API statuses that carry no forecast.
  static const Map<String, String> _mlStatusLabels = {
    'insufficient_data': 'Collecting data',
    'stale_data': 'Sensor offline',
    'out_of_training_range': 'Out of range',
  };

  Future<void> _fetchMLInsights() async {
    final user = FirebaseAuth.instance.currentUser;
    setState(() => _mlLoading = true);

    try {
      // The server reads Firestore itself and caches its answer for ~45 s,
      // so calling this every minute does not multiply Firestore reads.
      final result = await MlService.fetchForecast(user: user);

      if (!mounted) return;
      if (FirebaseAuth.instance.currentUser?.uid != user?.uid) {
        await _fetchMLInsights();
        return;
      }
      final status = result['status'] as String? ?? '';
      final isOk = status == 'ok';
      setState(() {
        _mlCondition = isOk
            ? (result['risk_level'] as String? ?? 'Unavailable')
            : (_mlStatusLabels[status] ?? 'Unavailable');
        // Keep the forecast's monitoring context without repeating the API's
        // sprinkler instructions, which do not account for drying or history.
        _mlRecommendations = [
          if (isOk)
            switch (_mlCondition) {
              'Good' => 'The forecast indicates stable surface temperatures.',
              'Needs Attention' =>
                'Surface temperatures may rise. Check ventilation, water, and shade.',
              'High Risk' =>
                'Surface temperatures may rise significantly. Check your pig for signs of distress.',
              _ => 'Use current readings to guide monitoring.',
            }
          else
            result['message'] as String? ??
                result['detail'] as String? ??
                'No forecast available.',
        ];
        _mlForecast15 = isOk
            ? (result['predicted_pig_temp_15min_c'] as num?)?.toDouble()
            : null;
        _mlForecast30 = isOk
            ? (result['predicted_pig_temp_30min_c'] as num?)?.toDouble()
            : null;
        _mlSyntheticOnly = result['synthetic_only_model'] as bool? ?? false;
        _mlDisclaimer = result['disclaimer'] as String? ?? '';
        _mlLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      if (FirebaseAuth.instance.currentUser?.uid != user?.uid) {
        await _fetchMLInsights();
        return;
      }
      final (condition, message) = switch (error) {
        MlAuthFailure.signInRequired => (
          'Sign in required',
          'Please sign in again to access ML forecasts.',
        ),
        MlAuthFailure.accountForbidden => (
          'Restricted',
          'This account isn’t authorized for ML forecasts.',
        ),
        _ => (
          'Unavailable',
          'Forecast service unreachable. Check your internet connection.',
        ),
      };
      setState(() {
        _mlCondition = condition;
        _mlRecommendations = [message];
        _mlForecast15 = null;
        _mlForecast30 = null;
        _mlSyntheticOnly = false;
        _mlDisclaimer = '';
        _mlLoading = false;
      });
    }
  }

  // ── Sprinkler toggle ─────────────────────────
  bool _isSprinklerDialogOpen = false;

  Future<void> _confirmSprinkler() async {
    if (_isSprinklerLoading || _isSprinklerDialogOpen) return;
    _isSprinklerDialogOpen = true;
    final isOn = sprinklerNotifier.value;
    try {
      await handleManualSprinklerAction(
        context,
        isOn: isOn,
        sensorOnline: LiveSensorService.sensorStatus.value == 'Sensor Online',
        dryingElapsed: widget.sprinklerController?.activeDryingElapsed,
        activationError: LiveSensorService.manualSprinklerActivationError,
        isStillCurrent: () => mounted && sprinklerNotifier.value == isOn,
        onToggle: _toggleSprinkler,
      );
    } finally {
      _isSprinklerDialogOpen = false;
    }
  }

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
            .then<void>((_) {})
            .catchError((e) {
              debugPrint('[Sprinkler] LAN command failed: $e');
            }),
      );

      await FirebaseFirestore.instance
          .collection('sprinkler_command')
          .doc('pending')
          .set({'state': turnOn ? 'on' : 'off'});

      if (!mounted) return;

      final now = DateTime.now();
      setState(() => _localIsActivated = turnOn);
      sprinklerToggledAt = DateTime.now();
      sprinklerNotifier.value = turnOn;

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
        SprinklerMemory.save();
        _sprinklerJustToggled = true;

        setState(() {
          _lastActivated = timeStr;
          _date = dateStr;
          _duration = '0s';
          _isSprinklerLoading = false;
        });
        _startDurationTimer(now);
      } else {
        String finalDuration = '--';
        if (_sprinklerActivatedAt != null) {
          final elapsed = DateTime.now().difference(_sprinklerActivatedAt!);
          final mins = elapsed.inMinutes;
          final secs = elapsed.inSeconds % 60;
          finalDuration = mins > 0 ? '${mins}m ${secs}s' : '${secs}s';
        }
        SprinklerMemory.duration = finalDuration;
        SprinklerMemory.status = "OFF";
        SprinklerMemory.activatedAt = null;
        SprinklerMemory.save();
        _stopDurationTimer();
        _sprinklerJustToggled = true;

        setState(() {
          _isSprinklerLoading = false;
          _duration = finalDuration;
        });
      }

      if (mounted) {
        CustomSnackbar.show(
          context: context,
          message: turnOn
              ? SprinklerMessages.starting
              : SprinklerMessages.stopping,
        );
      }

      // Give the ESP32 time to apply the command. sprinklerToggledAt (25 s)
      // also stops stale live data from flipping the button back.
      // Live data will arrive via LiveSensorService's normal cadence —
      // no manual re-fetch needed here anymore.
      await Future.delayed(const Duration(milliseconds: 6000));
      if (mounted) {
        setState(() => _sprinklerJustToggled = false);
      }
    } catch (e) {
      debugPrint('[Sprinkler] command failed: $e');
      if (mounted) {
        setState(() => _isSprinklerLoading = false);
        CustomSnackbar.show(
          context: context,
          isError: true,
          message: SprinklerMessages.commandFailed,
        );
      }
    }
  }

  // ── Decoration helper ────────────────────────

  BoxDecoration _bentoDecoration(bool isDark, {Color? accentColor}) {
    final palette = isDark ? PrismColors.dark : PrismColors.light;
    return BoxDecoration(
      color: palette.surface,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(
        color: accentColor?.withValues(alpha: 0.28) ?? palette.border,
        width: 1.2,
      ),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.05),
          blurRadius: 14,
          offset: const Offset(0, 5),
        ),
      ],
    );
  }

  Future<void> _refreshDashboard() async {
    await SensorMemory.load();
    if (!mounted) return;
    if (LiveSensorService.latestData.value != null) {
      _onLiveDataChanged();
    }
    await LiveSensorService.refreshNow();
    if (!mounted) return;
    await Future.wait([
      _loadNextVaccineSchedule(),
      if (!_mlLoading) _fetchMLInsights(),
    ]);
  }

  // ── Build ────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    return RefreshIndicator(
      onRefresh: _refreshDashboard,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: Padding(
          padding: PrismSpacing.pagePadding,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: PrismSpacing.maxContentWidth,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const AppTopBar(title: 'Home'),
                  const SizedBox(height: 12),
                  _buildHeader(isDarkMode),
                  const SizedBox(height: 12),
                  _buildStatusBanner(),
                  const SizedBox(height: 20),
                  const PrismSectionHeader(
                    title: 'Live readings',
                    subtitle: 'Current conditions from the farm sensors',
                  ),
                  const SizedBox(height: 12),
                  _buildReadingsRow(),
                  const SizedBox(height: 16),
                  if (widget.sprinklerController case final controller?) ...[
                    SprinklerRecommendationCard(
                      controller: controller,
                      decorationFor: (color) =>
                          _bentoDecoration(isDarkMode, accentColor: color),
                    ),
                    const SizedBox(height: 16),
                  ],
                  const PrismSectionHeader(
                    title: 'Today at a glance',
                    subtitle:
                        'Highest readings, sprinkler, vaccination and water level',
                  ),
                  const SizedBox(height: 12),
                  _buildQuickStatsRow(isDarkMode),
                  const SizedBox(height: 12),
                  _buildBottomStatsRow(isDarkMode),
                  const SizedBox(height: 20),
                  _buildThermalHeatmap(isDarkMode),
                  const SizedBox(height: 20),
                  _buildRecommendationCard(isDarkMode),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(bool isDark) {
    final c = context.prism;
    return Row(
      children: [
        CircleAvatar(
          radius: 24,
          backgroundColor: c.surfaceAlt,
          child: Icon(Symbols.account_circle, size: 44, color: c.textSecondary),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const CustomText(
                type: TextType.username,
                prefix: 'Hello, ',
                suffix: ' 👋',
                fontSize: 22,
              ),
              const SizedBox(height: 2),
              Text(
                "Here's what's happening in your farm.",
                style: PrismText.bodySmall.copyWith(color: c.textSecondary),
              ),
            ],
          ),
        ),
      ],
    );
  }

  bool get _isSensorConnecting =>
      LiveSensorService.sensorConnecting.value &&
      LiveSensorService.sensorStatus.value != 'Sensor Online' &&
      LiveSensorService.connectionStatus.value != 'No Connection';

  Widget _buildStatusBanner() {
    final connStatus = LiveSensorService.connectionStatus.value;
    final sensStatus = LiveSensorService.sensorStatus.value;
    final isLive = connStatus == "Live";
    final isNoInternet = connStatus == "No Connection";
    final sensorOnline = sensStatus == "Sensor Online";
    final sensorConnecting = _isSensorConnecting;

    final StatusTone tone;
    final IconData icon;
    final String title;
    final String message;
    if (isNoInternet) {
      tone = StatusTone.warning;
      icon = Icons.wifi_off;
      title = 'No internet connection';
      message = 'Readings are paused until the phone is back online.';
    } else if (isLive && sensorOnline) {
      tone = StatusTone.success;
      icon = Icons.sensors;
      title = 'All sensors online';
      message = 'Live readings are coming in from the farm.';
    } else if (sensorConnecting || sensorOnline) {
      tone = StatusTone.info;
      icon = Icons.sync;
      title = 'Connecting to sensors…';
      message = sensorConnecting
          ? 'Getting the first readings. This usually takes a few seconds.'
          : 'This usually takes a few seconds.';
    } else {
      tone = StatusTone.danger;
      icon = Icons.sensors_off;
      title = 'Sensor offline';
      message = 'Check the device power and Wi-Fi connection.';
    }

    return PrismStatusBanner(
      tone: tone,
      icon: icon,
      title: title,
      message: message,
      updatedAt: _lastUpdated,
    );
  }

  Widget _buildReadingsRow() {
    final c = context.prism;
    final sensStatus = LiveSensorService.sensorStatus.value;
    final connStatus = LiveSensorService.connectionStatus.value;
    final isConnecting = _isSensorConnecting;
    final isOffline =
        !isConnecting &&
        (sensStatus == "Sensor Offline" || connStatus == "No Connection");
    final canShowReading = !isOffline && !isConnecting;
    final unavailableLabel = isConnecting
        ? 'Checking'
        : (isOffline ? 'Offline' : 'No reading');
    final unavailableTone = isConnecting
        ? StatusTone.info
        : (isOffline ? StatusTone.danger : StatusTone.neutral);

    final displayTemp = _tempMax > 0 ? _tempMax : _lastKnownTemp;
    final displayHumidity = _humidityLive > 0
        ? _humidityLive
        : _lastKnownHumidity;
    final tempReady = canShowReading && displayTemp > 0;
    final humReady = canShowReading && displayHumidity > 0;
    final airReady = canShowReading && _airTempLive > 0;
    final tempSeverity = monitoringSeverityFor(
      displayTemp > 0 ? displayTemp : MonitoringThresholds.pigTempHigh,
      low: MonitoringThresholds.pigTempLow,
      high: MonitoringThresholds.pigTempHigh,
      elevatedMargin: 1.0,
      criticalMargin: 2.0,
    );
    final humSeverity = monitoringSeverityFor(
      displayHumidity,
      low: MonitoringThresholds.humidityLow,
      high: MonitoringThresholds.humidityHigh,
      elevatedMargin: 5,
      criticalMargin: 10,
    );
    final airSeverity = monitoringSeverityFor(
      _airTempLive,
      low: MonitoringThresholds.airTempLow,
      high: MonitoringThresholds.airTempHigh,
      elevatedMargin: 3,
      criticalMargin: 6,
    );
    StatusTone toneForSeverity(MonitoringSeverity severity) =>
        switch (severity) {
          MonitoringSeverity.normal => StatusTone.success,
          MonitoringSeverity.low => StatusTone.info,
          MonitoringSeverity.elevated => StatusTone.warning,
          MonitoringSeverity.critical => StatusTone.danger,
        };

    final tempTone = tempReady
        ? toneForSeverity(tempSeverity)
        : unavailableTone;
    final tempCardStatus = _isLoading
        ? null
        : (tempReady
              ? monitoringSeverityLabel(tempSeverity)
              : unavailableLabel);
    final tempText = tempReady ? displayTemp.toStringAsFixed(1) : '--';
    final now = DateTime.now();
    final dateLabel = DateFormat('MMM d, yyyy').format(now);
    final openHumidity =
        widget.onOpenHumidityMonitoring ?? widget.onOpenMonitoring;
    // Width weights follow the label capacity so the longer air-temperature
    // label gets a little more room while both cards stay the same height.
    final humFlex = 'Air Humidity – DHT22'.length;
    final airFlex = 'Air Temperature – DHT22'.length;

    // All three live readings share the same card design. The primary pig
    // card keeps the established button position: date above the sprinkler
    // action on the right, with the reading and status on the left.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SensorReadingCard(
          label: 'Pig Surface Temperature – AMG8833',
          value: '$tempText°C',
          icon: Icons.thermostat_outlined,
          accent: c.pigTemp,
          statusLabel: tempCardStatus,
          statusTone: tempTone,
          loading: _isLoading,
          muted: !tempReady,
          onTap: widget.onOpenMonitoring,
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
        ),
        const SizedBox(height: 12),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: humFlex,
                child: SensorReadingCard(
                  label: 'Air Humidity – DHT22',
                  value: humReady
                      ? '${displayHumidity.toStringAsFixed(1)}%'
                      : '--',
                  icon: Icons.water_drop_outlined,
                  accent: c.humidity,
                  statusLabel: _isLoading
                      ? null
                      : (humReady
                            ? monitoringSeverityLabel(humSeverity)
                            : unavailableLabel),
                  statusTone: humReady
                      ? toneForSeverity(humSeverity)
                      : unavailableTone,
                  loading: _isLoading,
                  muted: !humReady,
                  onTap: openHumidity,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: airFlex,
                child: SensorReadingCard(
                  label: 'Air Temperature – DHT22',
                  value: airReady
                      ? '${_airTempLive.toStringAsFixed(1)}°C'
                      : '--',
                  icon: Icons.air,
                  accent: c.airTemp,
                  statusLabel: _isLoading
                      ? null
                      : (airReady
                            ? monitoringSeverityLabel(airSeverity)
                            : unavailableLabel),
                  statusTone: airReady
                      ? toneForSeverity(airSeverity)
                      : unavailableTone,
                  loading: _isLoading,
                  muted: !airReady,
                  onTap: openHumidity,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  //THERMAL HEATMAP LOCATION
  Widget _buildThermalHeatmap(bool isDark) {
    final c = context.prism;
    final isConnecting = _isSensorConnecting;
    final sensorOffline =
        !isConnecting &&
        (LiveSensorService.sensorStatus.value == "Sensor Offline" ||
            LiveSensorService.connectionStatus.value == "No Connection");

    final validPixels = _thermalPixels
        .where((t) => t.isFinite && t > 0 && t < 80)
        .toList();

    final hasThermalData = validPixels.length == 64;

    final minTemp = hasThermalData
        ? validPixels.reduce((a, b) => a < b ? a : b)
        : 0.0;

    final maxTemp = hasThermalData
        ? validPixels.reduce((a, b) => a > b ? a : b)
        : 0.0;
    final maxTone = switch (monitoringSeverityFor(
      maxTemp,
      low: MonitoringThresholds.pigTempLow,
      high: MonitoringThresholds.pigTempHigh,
      elevatedMargin: 1.0,
      criticalMargin: 2.0,
    )) {
      MonitoringSeverity.normal => StatusTone.success,
      MonitoringSeverity.low => StatusTone.info,
      MonitoringSeverity.elevated => StatusTone.warning,
      MonitoringSeverity.critical => StatusTone.danger,
    };

    return PrismCard(
      padding: const EdgeInsets.all(16),
      accent: c.pigTemp,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: c.pigTemp.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(Icons.thermostat, size: 18, color: c.pigTemp),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Thermal heatmap",
                      style: PrismText.cardTitle.copyWith(color: c.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      "AMG8833 surface temperature view",
                      style: PrismText.bodySmall.copyWith(
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (hasThermalData && !sensorOffline && !isConnecting) ...[
                const SizedBox(width: 8),
                StatusPill(
                  label: "Max ${maxTemp.toStringAsFixed(1)}°C",
                  tone: maxTone,
                  dense: true,
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          if (sensorOffline || isConnecting || !hasThermalData)
            Container(
              height: 220,
              width: double.infinity,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.surfaceAlt,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: c.border),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    sensorOffline ? Icons.cloud_off : Icons.thermostat_outlined,
                    size: 34,
                    color: c.textMuted,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    sensorOffline
                        ? "Sensor offline"
                        : isConnecting
                        ? "Connecting to sensors…"
                        : "Waiting for thermal data…",
                    textAlign: TextAlign.center,
                    style: PrismText.label.copyWith(color: c.textSecondary),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    "The heat map will appear when readings arrive.",
                    textAlign: TextAlign.center,
                    style: PrismText.bodySmall.copyWith(color: c.textMuted),
                  ),
                ],
              ),
            )
          else
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: ThermalMapPainter(
                          pixels: _thermalPixels,
                          minTemp: minTemp,
                          maxTemp: maxTemp,
                        ),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              Text(
                hasThermalData && !isConnecting
                    ? "${minTemp.toStringAsFixed(1)}°C"
                    : "--",
                style: PrismText.bodySmall.copyWith(
                  color: c.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Container(
                  height: 8,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    gradient: const LinearGradient(
                      colors: [
                        Colors.blue,
                        Colors.cyan,
                        Colors.green,
                        Colors.yellow,
                        Colors.red,
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                hasThermalData && !isConnecting
                    ? "${maxTemp.toStringAsFixed(1)}°C"
                    : "--",
                style: PrismText.bodySmall.copyWith(
                  color: c.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            "Colors show surface temperature across the sensor's view.",
            style: PrismText.bodySmall.copyWith(color: c.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickStatsRow(bool isDark) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _buildQuickStatsCard(isDark)),
          const SizedBox(width: 12),
          Expanded(
            child: widget.sprinklerController == null
                ? _buildSprinklerInfoCard(isDark)
                : ListenableBuilder(
                    listenable: widget.sprinklerController!,
                    builder: (_, _) => _buildSprinklerInfoCard(isDark),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _quickStat(String label, String? value) {
    final c = context.prism;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: PrismText.label.copyWith(color: c.textSecondary)),
          const SizedBox(height: 2),
          Text(
            value ?? 'No reading yet',
            style: value == null
                ? PrismText.bodySmall.copyWith(
                    fontWeight: FontWeight.w500,
                    color: c.textMuted,
                  )
                : TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickStatsCard(bool isDark) {
    final c = context.prism;
    final maxPig = _tempMaxToday > 0 ? _tempMaxToday : null;
    final maxAir = _airTempMaxToday > 0 ? _airTempMaxToday : null;
    final maxHum = _humidityMaxToday > 0 ? _humidityMaxToday : null;
    return PrismCard(
      padding: const EdgeInsets.all(16),
      accent: c.pigTemp,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: c.pigTemp.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  Symbols.bar_chart_4_bars,
                  size: 17,
                  color: c.pigTemp,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  "Today's highest",
                  style: PrismText.cardTitle.copyWith(color: c.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _quickStat(
            "Pig Surface Temperature – AMG8833",
            maxPig == null ? null : '${maxPig.toStringAsFixed(1)}°C',
          ),
          _quickStat(
            "Air Temperature – DHT22",
            maxAir == null ? null : '${maxAir.toStringAsFixed(1)}°C',
          ),
          _quickStat(
            "Air Humidity – DHT22",
            maxHum == null ? null : '${maxHum.toStringAsFixed(1)}%',
          ),
        ],
      ),
    );
  }

  Widget _buildSprinklerInfoCard(bool isDark) {
    final c = context.prism;
    final controller = widget.sprinklerController;
    final run = controller?.latestStartedRun;
    final loggedStart = run?.startedAt?.toLocal();
    final activeStart =
        controller?.activeRun?.startedAt?.toLocal() ??
        (_localIsActivated ? _sprinklerActivatedAt : null);
    var start = _lastActivationAt;
    if (activeStart != null && (start == null || activeStart.isAfter(start))) {
      start = activeStart;
    }
    var duration = _duration;
    // Device logs and live telemetry use whole seconds. A phone command can
    // carry milliseconds for the same run.
    if (loggedStart != null &&
        (start == null ||
            loggedStart.millisecondsSinceEpoch ~/ 1000 >=
                start.millisecondsSinceEpoch ~/ 1000)) {
      start = loggedStart;
      final elapsed = run?.duration;
      if (elapsed != null && run?.status != RunStatus.inProgress) {
        duration = elapsed.inMinutes > 0
            ? '${elapsed.inMinutes}m ${elapsed.inSeconds % 60}s'
            : '${elapsed.inSeconds}s';
      }
    }

    return PrismCard(
      padding: const EdgeInsets.all(16),
      accent: c.pump,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: c.pump.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(Symbols.shower, size: 17, color: c.pump),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  "Sprinkler details",
                  style: PrismText.cardTitle.copyWith(color: c.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _quickStat(
            "Last run time",
            start == null
                ? (_lastActivated == "--" ? null : _lastActivated)
                : DateFormat('h:mm a').format(start),
          ),
          _quickStat(
            "Last run date",
            start == null
                ? (_date == "--" ? null : _date)
                : DateFormat('MMM d, yyyy').format(start),
          ),
          _quickStat("Duration", duration == "--" ? null : duration),
        ],
      ),
    );
  }

  Widget _buildVaxCard(bool isDark) {
    final c = context.prism;
    final name = _vaxMedName.trim();
    final hasVax = name.isNotEmpty && name != '--';
    return PrismCard(
      padding: const EdgeInsets.all(16),
      accent: c.warning,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: c.warning.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(Symbols.calendar_month, size: 17, color: c.warning),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  "Next vaccination",
                  style: PrismText.cardTitle.copyWith(color: c.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (!hasVax)
            Text(
              "No upcoming vaccination",
              style: PrismText.bodySmall.copyWith(color: c.textSecondary),
            )
          else ...[
            Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: c.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _vaxDateLabel == '--' ? 'Date to be confirmed' : _vaxDateLabel,
              style: PrismText.bodySmall.copyWith(color: c.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBottomStatsRow(bool isDark) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 360) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildVaxCard(isDark),
              const SizedBox(height: 12),
              _buildWaterLevelCard(isDark),
            ],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: _buildVaxCard(isDark)),
              const SizedBox(width: 12),
              Expanded(child: _buildWaterLevelCard(isDark)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildWaterLevelCard(bool isDark) {
    final c = context.prism;
    // Same offline rule used by the readings row: sensor offline OR no internet
    final sensStatus = LiveSensorService.sensorStatus.value;
    final connStatus = LiveSensorService.connectionStatus.value;
    final isConnecting = _isSensorConnecting;
    final isOffline =
        !isConnecting &&
        (sensStatus == "Sensor Offline" || connStatus == "No Connection");
    final hasLiveLink = !isOffline && !isConnecting;

    // When offline or still connecting, force Unknown regardless of the last stored value
    final displayStatus = hasLiveLink ? _waterStatus : "Unknown";
    final displayPct = hasLiveLink ? _waterPct : 0.0;

    final StatusTone tone;
    final String statusLabel;
    if (isConnecting) {
      tone = StatusTone.info;
      statusLabel = "Checking";
    } else {
      switch (displayStatus) {
        case "Full":
          tone = StatusTone.success;
          statusLabel = "Full";
        case "Normal":
          tone = StatusTone.info;
          statusLabel = "Normal";
        case "Low":
          tone = StatusTone.warning;
          statusLabel = "Low";
        case "Empty":
        case "Critical":
          tone = StatusTone.danger;
          statusLabel = displayStatus;
        default:
          tone = StatusTone.neutral;
          statusLabel = "Unknown";
      }
    }
    final barColor = c.toneFg(tone);

    return PrismCard(
      padding: const EdgeInsets.all(16),
      accent: c.water,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: c.water.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(Symbols.water_medium, size: 17, color: c.water),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  "Water level",
                  style: PrismText.cardTitle.copyWith(color: c.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                (isOffline || isConnecting)
                    ? "--"
                    : "${displayPct.toStringAsFixed(0)}%",
                style: TextStyle(
                  fontSize: 25,
                  fontWeight: FontWeight.w800,
                  color: c.textPrimary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const Spacer(),
              StatusPill(label: statusLabel, tone: tone, dense: true),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (displayPct / 100).clamp(0.0, 1.0),
              minHeight: 7,
              backgroundColor: c.surfaceAlt,
              valueColor: AlwaysStoppedAnimation<Color>(barColor),
            ),
          ),
          if (isOffline || isConnecting)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                isConnecting ? "Checking sensor connection…" : "Sensor offline",
                style: PrismText.bodySmall.copyWith(color: c.textSecondary),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildRecommendationCard(bool isDark) {
    final c = context.prism;
    final StatusTone tone;
    if (_mlCondition == "Good") {
      tone = StatusTone.success;
    } else if (_mlCondition == "Needs Attention") {
      tone = StatusTone.warning;
    } else if (_mlCondition == "High Risk") {
      tone = StatusTone.danger;
    } else {
      tone = StatusTone.neutral;
    }
    final conditionColor = c.toneFg(tone);
    final mutedText = c.textSecondary;
    final hasForecast = _mlForecast15 != null && _mlForecast30 != null;

    return PrismCard(
      accent: conditionColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: conditionColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  Icons.lightbulb_outline,
                  size: 18,
                  color: conditionColor,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  "Temperature forecast",
                  style: PrismText.cardTitle.copyWith(color: c.textPrimary),
                ),
              ),
              Tooltip(
                message:
                    "Forecast for pig surface temperature over the next 30 minutes, "
                    "generated by the PRiSM model from recent sensor readings.",
                child: Icon(Icons.info_outline, size: 18, color: c.textMuted),
              ),
              const SizedBox(width: 8),
              if (!_mlLoading && _mlCondition.isNotEmpty)
                StatusPill(label: _mlCondition, tone: tone),
            ],
          ),
          const SizedBox(height: 10),
          if (_mlLoading)
            Row(
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    "Forecasting pig surface temperature...",
                    style: PrismText.bodySmall.copyWith(color: mutedText),
                  ),
                ),
              ],
            )
          else if (_mlRecommendations.isEmpty)
            Text(
              "No forecast yet. Check your sensor connection.",
              style: PrismText.bodySmall.copyWith(color: mutedText),
            )
          else ...[
            if (hasForecast)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Icon(Icons.thermostat, size: 15, color: conditionColor),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        "Pig Surface Temperature – AMG8833:  "
                        "${_mlForecast15!.toStringAsFixed(1)}°C in 15 min  ·  "
                        "${_mlForecast30!.toStringAsFixed(1)}°C in 30 min",
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ..._mlRecommendations.map(
              (r) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Icon(Icons.circle, size: 6, color: conditionColor),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        r,
                        style: PrismText.bodySmall.copyWith(color: mutedText),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (!_mlLoading && hasForecast)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline, size: 14, color: c.textMuted),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      _mlSyntheticOnly
                          ? "Experimental forecast model · trained on simulated data"
                          : "Forecast model · using live sensor data",
                      style: PrismText.caption.copyWith(color: c.textMuted),
                    ),
                  ),
                ],
              ),
            ),
          if (!_mlLoading && _mlDisclaimer.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _mlDisclaimer,
                style: TextStyle(
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                  color: c.textMuted,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
