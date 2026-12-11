import 'package:prism_app/core/services/account_cache_policy.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:prism_app/core/widgets/snackbar.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import '../../../../core/widgets/app_top_bar.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../../../../core/widgets/text.dart';
import '../../../auth/presentation/cubits/profile_cubit.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../../../core/services/ml_service.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:prism_app/features/monitoring/data/today_max_service.dart';
import 'package:prism_app/features/sprinkler/data/sprinkler_repository.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_confirmation.dart';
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
// Replaces the old pattern where Dashboard, Temperature, and Humidity each
// ran their own Timer.periodic + http.getForAccount() against the ESP32. Now there's
// exactly ONE polling loop system-wide:
//
//   1. Try the ESP32's local HTTP endpoint first (fast, ~50-200ms, zero
//      Firestore cost). Works whenever the phone is on the same LAN as
//      the ESP32.
//   2. If that fails (phone is on mobile data / different WiFi / ESP32
//      unreachable), fall back to a Firestore snapshot listener on
//      live_sensor/latest — which the ESP32 pushes to every 10s. This
//      works from anywhere with internet.
//
// All three screens read from this service's ValueNotifiers instead of
// fetching themselves. This cuts redundant LAN calls 3x -> 1x and ensures
// Firestore reads (when away from home) only happen once system-wide
// instead of once per open screen.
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
      return 'Cannot activate the sprinkler until the water level is available.';
    }
    if (waterLevel <= 15) {
      return 'Water level is 15% or lower. Refill the tank before activating the sprinkler.';
    }
    return null;
  }

  static Timer? _timer;
  static StreamSubscription<DocumentSnapshot>? _firestoreSub;
  static StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  static bool _started = false;
  static bool _paused = false;
  static final _LiveLifecycle _lifecycle = _LiveLifecycle();

  // Staleness is judged against the PHONE's own clock at the moment a
  // reading is received (LAN response or Firestore snapshot) — never
  // against the ESP32's embedded 'timestamp' field. That field comes from
  // the ESP32's NTP sync; if NTP fails at boot the firmware falls back to
  // sending "1970-01-01T00:00:00Z" forever, which used to make every
  // reading look decades old and the sensor permanently "offline" even
  // though it kept pushing fresh data every few seconds.
  //
  // Kept at 15s (above the 10s ESP32 update and poll interval) so a
  // missed/offline reading is reflected within about one cycle. NOTE: this only controls
  // how fast the badge flips to "Sensor Offline" — flipping back to
  // "Sensor Online" already happens the instant any reading arrives, with
  // no waiting period. If plugging the sensor back in doesn't bring the
  // badge back online, no reading is arriving at all (check the
  // [LiveSensorService] debugPrint logs to see whether the LAN poll or the
  // Firestore fallback is the one failing).
  // Require 2 consecutive failed checks before showing Sensor Offline.
  static const int _maxConsecutiveFailures = 2;
  static int _consecutiveFailures = 0;

  /// How old the 'timestamp' field on a one-shot Firestore GET is allowed
  /// to be before it's trusted as proof the sensor is currently live. A
  /// plain .getForAccount() (unlike a LAN response or a listener's change event)
  /// just returns whatever is currently stored, so this is what actually
  /// catches the "ESP32 unplugged, doc frozen" case for that path.
  static const int _oneShotGetFreshnessLimitSeconds = 30;

  /// Wall-clock time this phone last actually received a reading.
  static DateTime? _lastUpdateReceivedAt;

  /// When the ESP32 last answered on the local network.
  static DateTime? _lastLanOkAt;

  /// True while the phone is on the same WiFi as the ESP32, so data can be
  /// read from it directly instead of from Firestore.
  static bool get isOnLan =>
      _lastLanOkAt != null &&
      DateTime.now().difference(_lastLanOkAt!).inSeconds <= 30;

  /// When the Firestore listener last delivered a fresh snapshot. While this
  /// is recent, polls skip the one-shot GET.
  static DateTime? _lastListenerEventAt;

  /// ESP32 pushes every 10s; allows for one push of upload latency.
  static const int _listenerFreshSeconds = 20;

  /// Latest raw sensor JSON, however it was sourced (LAN or Firestore).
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

  // Advice uses only fresh controller telemetry. The existing button notifier
  // also reflects requested commands and must not be used as confirmation.
  static final recommendationTelemetry = ValueNotifier<SprinklerTelemetry?>(null);
  static String? _recommendationUid;

  static SprinklerTelemetry? readRecommendationTelemetry() =>
      !_paused && _recommendationUid == AccountCachePolicy.currentUid &&
          sensorStatus.value == 'Sensor Online'
      ? recommendationTelemetry.value
      : null;

  /// Call once, guarded, from DashboardScreen.initState().
  static void start() {
    if (_started) return;
    _started = true;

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
    _firestoreSub?.cancel();
    _firestoreSub = null;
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

  /// Guards against overlapping polls — the LAN request (2s timeout) plus a
  /// possible reachability check (DNS lookup, up to a few seconds) can take
  /// longer than the 5s timer interval, so without this a second _poll()
  /// could start while the first is still resolving and race it.
  static bool _polling = false;

  /// Age (in seconds) of a Firestore-sourced reading's own 'timestamp'
  /// field, vs. the phone's wall clock. Null if there's no usable
  /// timestamp. Used to tell a genuinely fresh reading apart from "this is
  /// just whatever was last stored," which a plain .getForAccount() or the first
  /// event after a listener (re)subscribe can both hand back even when the
  /// ESP32 has been unplugged for hours.
  static int? _dataAgeSeconds(Map<String, dynamic>? data) {
    final ts = data?['timestamp'];
    DateTime? t;
    if (ts is Timestamp) {
      t = ts.toDate();
    } else if (ts is String) {
      t = DateTime.tryParse(ts);
    }
    // Missing, unparseable, or NTP-failed (1970) timestamp = unknown age.
    if (t == null || t.year < 2020) {
      debugPrint(
        '[LiveSensorService] timestamp unusable: raw=$ts parsed=$t '
        '(null = missing/unparseable, year<2020 = ESP32 NTP failed)',
      );
      return null;
    }
    return DateTime.now().toUtc().difference(t.toUtc()).inSeconds;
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
    // instead of only after LAN + Firestore both fail. Updates the badge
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

    // 1. LAN first — fastest path, zero Firestore read cost.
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
      // On LAN the Firestore listener only costs a read per ESP32 push.
      await _detachFirestoreFallback();
      return;
    }

    // Listener is already delivering fresh pushes — a one-shot GET would
    // just pay a second read for the same document.
    if (_firestoreSub != null &&
        _lastListenerEventAt != null &&
        DateTime.now().difference(_lastListenerEventAt!).inSeconds <=
            _listenerFreshSeconds) {
      debugPrint('[LiveSensorService] Firestore listener fresh — skipping GET');
      return;
    }

    // 2. LAN failed — try a direct one-shot Firestore read first. Some
    // networks silently throttle or kill long-lived streaming connections
    // (which the snapshot listener below depends on) while still letting
    // discrete short HTTPS request/response calls through fine — exactly
    // like the ESP32's own pushes, which always succeed on the same kind
    // of network. A plain .getForAccount() is a single request/response, so it isn't
    // affected by that.
    //
    // Unlike a LAN response or a listener's change event, a one-shot .getForAccount()
    // is NOT proof the sensor is live right now — it just returns whatever
    // document is currently stored, even if it's hours old (e.g. the ESP32
    // got unplugged). So this path — and only this path — has to check the
    // document's own 'timestamp' field for actual recency before trusting
    // it. Threshold is generous (well above the ~3-7s push interval) to
    // tolerate normal network/round-trip delay without false negatives.
    try {
      final doc = await FirebaseFirestore.instance
          .collection('live_sensor')
          .doc('latest')
          .getForAccount(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 3));
      final d = doc.data();
      final ageSeconds = _dataAgeSeconds(d);
      debugPrint(
        '[LiveSensorService] Firestore GET returned after ${sw.elapsedMilliseconds} ms | '
        'fromCache=${doc.metadata.isFromCache} | '
        'raw timestamp=${d?['timestamp']} (${d?['timestamp'].runtimeType}) | '
        'age=${ageSeconds}s | limit=${_oneShotGetFreshnessLimitSeconds}s',
      );
      if (d != null &&
          ageSeconds != null &&
          ageSeconds <= _oneShotGetFreshnessLimitSeconds) {
        debugPrint(
          '[LiveSensorService] Firestore one-shot GET OK (age ${ageSeconds}s)',
        );
        _attachFirestoreFallbackIfNeeded(); // keep it warm in case it does work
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
        _attachFirestoreFallbackIfNeeded();
        final hasNet = await _hasRealInternet();
        connectionStatus.value = hasNet ? "Live" : "No Connection";
        sensorStatus.value = "Sensor Offline";
        SensorMemory.lastConnectionStatus = connectionStatus.value;
        SensorMemory.lastSensorStatus = "Sensor Offline";
        return;
      } else if (d != null) {
        // ageSeconds == null (missing/1970 timestamp): age unknown, so
        // fall through to the failure counter below.
        debugPrint(
          '[LiveSensorService] doc has unusable timestamp — treating as no data',
        );
      }
    } catch (e) {
      debugPrint('[LiveSensorService] Firestore one-shot GET failed: $e');
    }

    // 3. One-shot GET also failed/returned nothing — ensure the Firestore
    // listener is attached anyway (free extra coverage if the network
    // allows it after all), then fall back to the staleness check.
    _attachFirestoreFallbackIfNeeded();
    await _checkStaleness();
  }

  static Future<void> _detachFirestoreFallback() async {
    if (_firestoreSub == null) return;
    debugPrint(
      '[LiveSensorService] LAN reachable — detaching Firestore listener',
    );
    await _firestoreSub?.cancel();
    _firestoreSub = null;
    _lastListenerEventAt = null;
  }

  static void _attachFirestoreFallbackIfNeeded() {
    if (_paused) return;
    if (_firestoreSub != null) return;
    debugPrint('[LiveSensorService] attaching Firestore fallback listener');
    _firestoreSub = FirebaseFirestore.instance
        .collection('live_sensor')
        .doc('latest')
        .snapshotsForAccount()
        .listen(
          (snap) {
            if (!snap.exists) {
              debugPrint('[LiveSensorService] Firestore snapshot: doc missing');
              return;
            }
            final data = snap.data();
            if (data == null) return;
            // The FIRST snapshot delivered right after (re)subscribing is
            // just "whatever is currently stored," not proof of a fresh
            // write — same trap as the one-shot GET above. Only trust it
            // if the doc's own timestamp is actually recent, otherwise a
            // reattach right after the ESP32 gets unplugged would still
            // flash "Online" once using the stale last-known reading.
            final ageSeconds = _dataAgeSeconds(data);
            if (ageSeconds == null ||
                ageSeconds > _oneShotGetFreshnessLimitSeconds) {
              debugPrint(
                '[LiveSensorService] Firestore snapshot stale (age ${ageSeconds}s) — ignoring',
              );
              return;
            }
            debugPrint(
              '[LiveSensorService] Firestore snapshot received (age ${ageSeconds}s)',
            );
            _lastListenerEventAt = DateTime.now();
            _markOnline(data, forRecommendation: !snap.metadata.isFromCache);
          },
          onError: (e) {
            // A Firestore stream that hits an error (auth token refresh,
            // transient network blip, etc.) terminates for good — it will
            // never deliver another snapshot. Previously this left
            // _firestoreSub pointing at that dead subscription forever,
            // so the fallback was never re-attached. If LAN also wasn't
            // reachable at that moment, no data source was left at all
            // and the app got stuck "offline" permanently after the
            // first hiccup. Clearing it here lets the next _poll() tick
            // (every 5s) resubscribe automatically.
            debugPrint('[LiveSensorService] Firestore listener error: $e');
            _firestoreSub = null;
          },
          onDone: () {
            debugPrint('[LiveSensorService] Firestore listener closed');
            _firestoreSub = null;
          },
        );
  }

  /// Only call this once a reading is already known to be live: a LAN
  /// response is live by construction (a dead ESP32 wouldn't answer at
  /// all), while Firestore-sourced data must first pass the
  /// [_dataAgeSeconds] freshness check at the call site.
  static void _markOnline(
    Map<String, dynamic> data, {
    bool fromLan = false,
    bool forRecommendation = true,
  }) {
    debugPrint('[LiveSensorService] _markOnline data=$data');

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

    sensorStatus.value = "Sensor Offline";
    SensorMemory.lastSensorStatus = "Sensor Offline";

    debugPrint(
      '[LiveSensorService] Sensor Offline after '
      '$_consecutiveFailures consecutive failed checks',
    );

    // Allow Firestore listener to reconnect on the next poll.
    if (hasNet) {
      await _firestoreSub?.cancel();
      _firestoreSub = null;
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
    _firestoreSub?.cancel();
    _firestoreSub = null;
    _connectivitySub?.cancel();
    _connectivitySub = null;
    _sprinklerCmdSub?.cancel();
    _sprinklerCmdSub = null;
    WidgetsBinding.instance.removeObserver(_lifecycle);
    _started = false;
    _paused = false;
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
            'lastActivated': lastActivated,
            'date': date,
            'duration': duration,
            'status': status,
            'activatedAt': activatedAt != null
                ? Timestamp.fromDate(activatedAt!)
                : null,
          });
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
  const DashboardScreen({super.key, this.sprinklerController});

  final SprinklerController? sprinklerController;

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

class _DashboardScreenState extends State<DashboardScreen>
    with SingleTickerProviderStateMixin {
  bool _isLoading = true;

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

  // AMG8833 thermal heatmap — 64 pixels (8x8)
  List<double> _thermalPixels = List.filled(64, 0.0);

  String _sprinklerStatus = "OFF";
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
  bool _sprinklerMemoryLoaded = false;
  bool _sprinklerJustToggled = false;
  // ignore: unused_field, prefer_final_fields
  double _lastMlTemp = 0;
  // ignore: unused_field, prefer_final_fields
  double _lastMlHumidity = 0;
  // ignore: unused_field
  DateTime? _lastMlRun;
  late bool _localIsActivated;

  bool _showingTemperature = false;
  late final AnimationController _fadeController;
  late final Animation<double> _fadeAnimation;
  Timer? _toggleTimer;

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

    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
      value: 1.0,
    );
    _fadeAnimation = CurvedAnimation(
      parent: _fadeController,
      curve: Curves.easeInOut,
    );

    context.read<ProfileCubit>().loadUserData();

    sprinklerNotifier.addListener(_onSprinklerNotifierChanged);
    tempMaxTodayNotifier.addListener(_onTempMaxNotifierChanged);
    humidityMaxTodayNotifier.addListener(_onHumidityMaxNotifierChanged);
    airTempMaxTodayNotifier.addListener(_onAirTempMaxNotifierChanged);

    // Listen to the shared service instead of polling ourselves.
    LiveSensorService.latestData.addListener(_onLiveDataChanged);
    LiveSensorService.connectionStatus.addListener(_onConnectionStatusChanged);
    LiveSensorService.sensorStatus.addListener(_onSensorStatusChanged);

    _initializeData();
  }

  @override
  void dispose() {
    _durationTimer?.cancel();
    _toggleTimer?.cancel();
    _hourlyRefreshTimer?.cancel();
    _fadeController.dispose();
    sprinklerNotifier.removeListener(_onSprinklerNotifierChanged);
    tempMaxTodayNotifier.removeListener(_onTempMaxNotifierChanged);
    humidityMaxTodayNotifier.removeListener(_onHumidityMaxNotifierChanged);
    airTempMaxTodayNotifier.removeListener(_onAirTempMaxNotifierChanged);
    LiveSensorService.latestData.removeListener(_onLiveDataChanged);
    LiveSensorService.connectionStatus.removeListener(
      _onConnectionStatusChanged,
    );
    LiveSensorService.sensorStatus.removeListener(_onSensorStatusChanged);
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
      'pig=${data['pigBodyTemp']} | room=${data['ambientTemp']} | water=${data['waterPct']}% '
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
        _sprinklerStatus = _localIsActivated ? "ON" : "OFF";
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
      // from live_sensor/latest in Firestore (fallback). Only the newest frame
      // is kept; no thermal history is stored.
      final rawThermalPixels = data['thermalPixels'];
      if (rawThermalPixels is List && rawThermalPixels.length == 64) {
        _thermalPixels = rawThermalPixels
            .map((e) => (e as num?)?.toDouble() ?? 0.0)
            .toList();
      }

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
        _sprinklerStatus = newVal ? "ON" : "OFF";
        if (!newVal && _sprinklerActivatedAt != null) {
          _stopDurationTimer(keepDuration: true);
          SprinklerMemory.duration = _duration;
          SprinklerMemory.status = "OFF";
          SprinklerMemory.activatedAt = null;
          SprinklerMemory.save();
        }
      });
    }

    // Schedule just started: fill in the Sprinkler Info card + timer.
    if (remote && newVal && _sprinklerActivatedAt == null) {
      final now = DateTime.now();
      final timeStr = DateFormat('h:mm a').format(now); // e.g. 6:00 PM
      final dateStr = DateFormat('MMM dd').format(now);

      SprinklerMemory.lastActivated = timeStr;
      SprinklerMemory.date = dateStr;
      SprinklerMemory.duration = '0s';
      SprinklerMemory.status = "ON";
      SprinklerMemory.activatedAt = now;
      SprinklerMemory.save();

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
    await Future.wait([SensorMemory.load(), SprinklerMemory.load()]);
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

      if (SprinklerMemory.lastActivated != "--") {
        _lastActivated = SprinklerMemory.lastActivated;
      }
      if (SprinklerMemory.date != "--") _date = SprinklerMemory.date;
      if (SprinklerMemory.duration != "--") {
        _duration = SprinklerMemory.duration;
      }
      _sprinklerStatus = SprinklerMemory.status;
      _sprinklerMemoryLoaded = true;

      if (SprinklerMemory.activatedAt != null && !_sprinklerJustToggled) {
        _localIsActivated = SprinklerMemory.status == "ON";
      }
    });

    // Resume duration timer if sprinkler was ON when app closed
    if (SprinklerMemory.activatedAt != null && _durationTimer == null) {
      _sprinklerActivatedAt = SprinklerMemory.activatedAt;
      _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        final e = DateTime.now().difference(SprinklerMemory.activatedAt!);
        final m = e.inMinutes;
        final s = e.inSeconds % 60;
        final d = m > 0 ? '${m}m ${s}s' : '${s}s';
        SprinklerMemory.duration = d;
        setState(() => _duration = d);
      });
    }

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

    _toggleTimer?.cancel();
    _toggleTimer = Timer.periodic(
      const Duration(seconds: 4),
      (_) => _crossfadeToggle(),
    );

    // Temperature sensor disabled — no graph to refresh hourly.
  }

  // ── Crossfade temp/humidity display ─────────

  Future<void> _crossfadeToggle() async {
    if (!mounted) return;
    await _fadeController.reverse();
    if (!mounted) return;
    setState(() => _showingTemperature = !_showingTemperature);
    await _fadeController.forward();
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
      final label =
          bestDate != null ? DateFormat('MMM dd').format(bestDate) : '--';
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
              'Needs Attention' => 'Surface temperatures may rise. Check ventilation, water, and shade.',
              'High Risk' => 'Surface temperatures may rise significantly. Check your pig for signs of distress.',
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

    final isOn = _localIsActivated;
    if (LiveSensorService.sensorStatus.value != "Sensor Online" && !isOn) {
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: const Row(
            children: [
              Icon(Icons.sensors_off, color: Color.fromARGB(255, 85, 21, 17), size: 20),
              SizedBox(width: 8),
              Text('Sensor Offline'),
            ],
          ),
          content: const Text(
            'Cannot activate the sprinkler while the sensor is offline. Please ensure the sensor is online and try again.',
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: const Text('OK', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );
      _isSprinklerDialogOpen = false;
      return;
    }

    final confirmed = await confirmManualSprinklerChange(
      context,
      turnOn: !isOn,
      dryingElapsed: widget.sprinklerController?.activeDryingElapsed,
    );

    _isSprinklerDialogOpen = false;
    if (!mounted || !confirmed || _localIsActivated != isOn) return;
    await _toggleSprinkler(!isOn);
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
          _sprinklerStatus = "ON";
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
          _sprinklerStatus = "OFF";
          _isSprinklerLoading = false;
          _duration = finalDuration;
        });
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
      if (mounted) {
        setState(() => _isSprinklerLoading = false);
        CustomSnackbar.show(
          context: context,
          isError: true,
          message: "Failed to send sprinkler command: $e",
        );
      }
    }
  }

  // ── Decoration helper ────────────────────────

  BoxDecoration _bentoDecoration(bool isDark, {Color? accentColor}) {
    return BoxDecoration(
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(
        color:
            accentColor?.withValues(alpha: 0.25) ??
            (isDark
                ? Colors.white.withValues(alpha: 0.07)
                : Colors.black.withValues(alpha: 0.06)),
        width: 1.2,
      ),
      boxShadow: [
        BoxShadow(
          color:
              accentColor?.withValues(alpha: 0.10) ??
              (isDark
                  ? Colors.black.withValues(alpha: 0.4)
                  : Colors.black.withValues(alpha: 0.08)),
          blurRadius: 16,
          offset: const Offset(0, 6),
        ),
        BoxShadow(
          color: isDark
              ? Colors.white.withValues(alpha: 0.03)
              : Colors.white.withValues(alpha: 0.9),
          blurRadius: 1,
          offset: const Offset(0, -1),
        ),
      ],
    );
  }

  // ── Build ────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    // Show ML card only when we have a result (loading or done with real data)
    // ignore: unused_local_variable
    final showMlCard = _mlLoading || _mlCondition.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.only(top: 16, left: 16, right: 16),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AppTopBar(),
            const SizedBox(height: 16),
            _buildHeader(isDarkMode),
            const SizedBox(height: 16),
            _buildWeatherCard(isDarkMode),
            const SizedBox(height: 16),
            _buildThermalHeatmap(isDarkMode),
            const SizedBox(height: 16),
            if (widget.sprinklerController case final controller?) ...[
              SprinklerRecommendationCard(
                controller: controller,
                decorationFor: (color) => _bentoDecoration(isDarkMode, accentColor: color),
              ),
              const SizedBox(height: 16),
            ],
            _buildQuickStatsRow(isDarkMode),
            const SizedBox(height: 16),
            _buildBottomStatsRow(isDarkMode),
            const SizedBox(height: 16),
            _buildRecommendationCard(isDarkMode),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(bool isDark) {
    final connStatus = LiveSensorService.connectionStatus.value;
    final sensStatus = LiveSensorService.sensorStatus.value;
    final isLive = connStatus == "Live";
    final isNoInternet = connStatus == "No Connection";
    final sensorOnline = sensStatus == "Sensor Online";
    final sensorColor = sensorOnline ? Colors.green : Colors.red;
    // When there's no internet at all, the ESP32 might be perfectly fine —
    // we simply have no way to check it. Saying "Sensor Offline" in that
    // case wrongly implies the device itself is broken. Show the same
    // "No Internet" reason on both pills instead of two conflicting
    // messages.
    final sensorLabel = isNoInternet
        ? "No Internet"
        : (sensorOnline ? "Sensor Online" : "Sensor Offline");

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            CircleAvatar(
              radius: 24,
              backgroundColor: Colors.transparent,
              child: Icon(
                Symbols.account_circle,
                size: 50,
                color: isDark ? Colors.white : Colors.black,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const CustomText(
                    type: TextType.username,
                    prefix: 'Hello, ',
                    suffix: '👋',
                    fontSize: 20,
                  ),
                  Text(
                    "Here's what's happening in your farm.",
                    style: TextStyle(
                      fontSize: 14,
                      color: isDark ? Colors.white60 : Colors.grey,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            _statusPill(
              isLive ? Icons.wifi : Icons.wifi_off,
              connStatus,
              isLive ? Colors.green : Colors.red,
            ),
            const SizedBox(width: 8),
            _statusPill(
              sensorOnline ? Icons.sensors : Icons.sensors_off,
              sensorLabel,
              sensorColor,
            ),
          ],
        ),
      ],
    );
  }

  Widget _statusPill(IconData icon, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWeatherCard(bool isDark) {
    final showTemp = _showingTemperature;
    final displayTemp = _tempMax > 0 ? _tempMax : _lastKnownTemp;
    final displayHumidity = _humidityLive > 0
        ? _humidityLive
        : _lastKnownHumidity;
    final sensStatus = LiveSensorService.sensorStatus.value;
    final connStatus = LiveSensorService.connectionStatus.value;
    final isOffline =
        sensStatus == "Sensor Offline" || connStatus == "No Connection";

    final value = _isLoading
        ? "--"
        : isOffline
        ? "--"
        : showTemp
        ? (displayTemp > 0 ? "${displayTemp.toStringAsFixed(1)}°" : "--")
        : (displayHumidity > 0
              ? "${displayHumidity.toStringAsFixed(1)}%"
              : "--");

    final icon = showTemp
        ? Icons.thermostat_outlined
        : Icons.water_drop_outlined;
    final iconColor = showTemp ? Colors.orange : Colors.blue;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _bentoDecoration(isDark),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FadeTransition(
                  opacity: _fadeAnimation,
                  child: Row(
                    children: [
                      Icon(icon, size: 14, color: iconColor),
                      const SizedBox(width: 4),
                      Text(
                        showTemp ? "Pig Body Temperature" : "Ambient Humidity",
                        style: TextStyle(
                          color: isDark ? Colors.white60 : Colors.grey,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                _isLoading
                    ? const SizedBox(
                        height: 40,
                        width: 40,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : FadeTransition(
                        opacity: _fadeAnimation,
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 300),
                          transitionBuilder: (child, animation) =>
                              SlideTransition(
                                position: Tween<Offset>(
                                  begin: const Offset(0, 0.2),
                                  end: Offset.zero,
                                ).animate(animation),
                                child: FadeTransition(
                                  opacity: animation,
                                  child: child,
                                ),
                              ),
                          child: Text(
                            value,
                            key: ValueKey(value),
                            style: TextStyle(
                              fontSize: 36,
                              fontWeight: FontWeight.bold,
                              color: isDark ? Colors.white : Colors.black,
                            ),
                          ),
                        ),
                      ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    _buildDot(isActive: showTemp, color: Colors.orange),
                    const SizedBox(width: 4),
                    _buildDot(isActive: !showTemp, color: Colors.blue),
                  ],
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: _isSprinklerLoading ? null : _confirmSprinkler,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              decoration: BoxDecoration(
                color: _isSprinklerLoading
                    ? Colors.grey.shade400
                    : _localIsActivated
                    ? Colors.green
                    : const Color(0xFFD32F2F),
                borderRadius: BorderRadius.circular(10),
              ),
              child: _isSprinklerLoading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _localIsActivated ? Icons.check_circle : Icons.shower,
                          color: Colors.white,
                          size: 18,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _localIsActivated ? 'Active' : 'Activate',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  //THERMAL HEATMAP LOCATION
  Widget _buildThermalHeatmap(bool isDark) {
    final sensorOffline =
        LiveSensorService.sensorStatus.value == "Sensor Offline" ||
        LiveSensorService.connectionStatus.value == "No Connection";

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
    final skinTemp = _tempMax > 0 ? _tempMax : _lastKnownTemp;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _bentoDecoration(isDark, accentColor: Colors.red),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ============================================================
          // HEADER
          // ============================================================
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.thermostat,
                  size: 20,
                  color: Colors.red,
                ),
              ),

              const SizedBox(width: 10),

              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Thermal Heatmap",
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white : Colors.black,
                      ),
                    ),

                    const SizedBox(height: 2),

                    Text(
                      "AMG8833 • Smooth thermal visualization",
                      style: TextStyle(
                        fontSize: 11,
                        color: isDark ? Colors.white60 : Colors.grey,
                      ),
                    ),
                  ],
                ),
              ),

              if (hasThermalData && !sensorOffline)
                Text(
                  "MAX ${skinTemp.toStringAsFixed(1)}°C",
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.red,
                  ),
                ),
            ],
          ),

          const SizedBox(height: 14),

          // ============================================================
          // THERMAL MAP
          // ============================================================
          if (sensorOffline || !hasThermalData)
            Container(
              height: 260,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.04)
                    : Colors.black.withValues(alpha: 0.03),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    sensorOffline ? Icons.cloud_off : Icons.thermostat_outlined,
                    size: 34,
                    color: isDark ? Colors.white38 : Colors.grey,
                  ),

                  const SizedBox(height: 8),

                  Text(
                    sensorOffline
                        ? "Sensor Offline"
                        : "Waiting for thermal data…",
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: isDark ? Colors.white70 : Colors.grey.shade700,
                    ),
                  ),

                  const SizedBox(height: 4),

                  Text(
                    "64 AMG8833 pixels",
                    style: TextStyle(
                      fontSize: 11,
                      color: isDark ? Colors.white38 : Colors.grey,
                    ),
                  ),
                ],
              ),
            )
          else
            AspectRatio(
              aspectRatio: 1,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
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

          const SizedBox(height: 12),

          // ============================================================
          // TEMPERATURE LEGEND
          // ============================================================
          Row(
            children: [
              Text(
                hasThermalData ? "${minTemp.toStringAsFixed(1)}°C" : "--",
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.white60 : Colors.grey,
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
                hasThermalData ? "${skinTemp.toStringAsFixed(1)}°C" : "--",
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.white60 : Colors.grey,
                ),
              ),
            ],
          ),

          const SizedBox(height: 6),

          // ============================================================
          // DESCRIPTION
          // ============================================================
          Text(
            "Surface temperature distribution within AMG8833 field of view",
            style: TextStyle(
              fontSize: 9,
              color: isDark ? Colors.white38 : Colors.grey,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDot({required bool isActive, required Color color}) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      width: isActive ? 16 : 6,
      height: 6,
      decoration: BoxDecoration(
        color: isActive ? color : color.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(3),
      ),
    );
  }

  Widget _buildQuickStatsRow(bool isDark) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _buildQuickStatsCard(isDark),
          ),
          const SizedBox(width: 5),
          Expanded(
            child: _buildSprinklerInfoCard(isDark),
          ),
        ],
      ),
    );
  }

    Widget _buildQuickStatsCard(bool isDark) {
    const accent = Color(0xFFE53935);
    final muted = isDark ? Colors.white60 : const Color(0xFF707070);

    Widget stat(String label, String value) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 10, color: muted)),
          Text(
            value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: isDark ? Colors.white : Colors.black,
            ),
          ),
        ],
      ),
    );

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _bentoDecoration(isDark, accentColor: accent),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Symbols.bar_chart_4_bars,
                  size: 15,
                  color: accent,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  "Quick Stats",
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: isDark ? Colors.white : Colors.black,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          stat(
            "Max Pig Temperature Today",
            _tempMaxToday == 0 ? '…' : '${_tempMaxToday.toStringAsFixed(1)}°C',
          ),
          stat(
            "Max Ambient Temperature Today",
            _airTempMaxToday == 0
                ? '…'
                : '${_airTempMaxToday.toStringAsFixed(1)}°C',
          ),
          stat(
            "Max Ambient Humidity Today",
            _humidityMaxToday == 0
                ? '…'
                : '${_humidityMaxToday.toStringAsFixed(1)}%',
          ),
        ],
      ),
    );
  }

    Widget _buildSprinklerInfoCard(bool isDark) {
    const accent = Color(0xFF1E88E5);
    final muted = isDark ? Colors.white60 : const Color(0xFF707070);

    Widget stat(String label, String value, {Color? valueColor}) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 10, color: muted)),
          Text(
            value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: valueColor ?? (isDark ? Colors.white : Colors.black),
            ),
          ),
        ],
      ),
    );

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _bentoDecoration(isDark, accentColor: accent),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Symbols.shower, size: 15, color: accent),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  "Sprinkler Info",
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: isDark ? Colors.white : Colors.black,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          stat(
            "Status",
            _sprinklerStatus,
            valueColor: _sprinklerStatus == "ON" ? Colors.green : null,
          ),
          stat(
            "Last Activated Time",
            _lastActivationAt == null
                ? _lastActivated
                : DateFormat('h:mm a').format(_lastActivationAt!),
          ),
          stat(
            "Last Activated Date",
            _lastActivationAt == null
                ? _date
                : DateFormat('MMM dd').format(_lastActivationAt!),
          ),
          stat("Duration", _duration),
        ],
      ),
    );
  }

  Widget _buildInfoCard(
    bool isDark,
    IconData icon,
    String title,
    List<String> items,
    Color iconColor,
  ) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _bentoDecoration(isDark, accentColor: iconColor),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, size: 15, color: iconColor),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: isDark ? Colors.white : Colors.black,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...items.map(
            (e) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                e,
                style: TextStyle(
                  color: isDark ? Colors.white60 : const Color(0xFF707070),
                  fontSize: 12,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomStatsRow(bool isDark) {
    return Row(
      children: [
        Expanded(
          child: _buildInfoCard(
            isDark,
            Symbols.calendar_month,
            "Vax Schedule",
            ["Vax name: $_vaxMedName", "Date: $_vaxDateLabel"],
            const Color(0xFFFB8C00),
          ),
        ),
        const SizedBox(width: 5),
        Expanded(child: _buildWaterLevelCard(isDark)),
      ],
    );
  }

  Widget _buildWaterLevelCard(bool isDark) {
    // Same offline rule used by the weather card: sensor offline OR no internet
    final sensStatus = LiveSensorService.sensorStatus.value;
    final connStatus = LiveSensorService.connectionStatus.value;
    final isOffline =
        sensStatus == "Sensor Offline" || connStatus == "No Connection";

    // When offline, force Unknown regardless of the last stored value
    final displayStatus = isOffline ? "Unknown" : _waterStatus;
    final displayPct = isOffline ? 0.0 : _waterPct;

    final statusColor = switch (displayStatus) {
      "Full" => Colors.green,
      "Normal" => Colors.blue,
      "Low" => Colors.orange,
      "Empty" || "Critical" => Colors.red.shade900,
      _ => Colors.grey,
    };

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _bentoDecoration(
        isDark,
        accentColor: const Color(0xFF1E88E5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E88E5).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Symbols.water_medium,
                  size: 15,
                  color: Color(0xFF1E88E5),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                "Water Level",
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                  color: isDark ? Colors.white : Colors.black,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            isOffline
                ? "Level: --"
                : "Level: ${displayPct.toStringAsFixed(0)}%",
            style: TextStyle(
              color: isDark ? Colors.white60 : const Color(0xFF707070),
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Text(
                "Status: ",
                style: TextStyle(
                  color: isDark ? Colors.white60 : const Color(0xFF707070),
                  fontSize: 12,
                ),
              ),
              Text(
                // Capitals, like LOW / NORMAL / HIGH on the other screens.
                displayStatus.toUpperCase(),
                style: TextStyle(
                  color: statusColor,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (displayPct / 100).clamp(0.0, 1.0),
              minHeight: 6,
              backgroundColor: isDark ? Colors.white12 : Colors.grey.shade200,
              valueColor: AlwaysStoppedAnimation<Color>(statusColor),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecommendationCard(bool isDark) {
    Color conditionColor = Colors.grey;
    if (_mlCondition == "Good") conditionColor = Colors.green;
    if (_mlCondition == "Needs Attention") conditionColor = Colors.amber;
    if (_mlCondition == "High Risk") conditionColor = Colors.red;
    final mutedText = isDark ? Colors.white60 : const Color(0xFF707070);
    final hasForecast = _mlForecast15 != null && _mlForecast30 != null;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _bentoDecoration(isDark, accentColor: conditionColor),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: conditionColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  Icons.lightbulb_outline,
                  size: 15,
                  color: conditionColor,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  "Temperature Forecast",
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: isDark ? Colors.white : Colors.black,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (!_mlLoading && _mlCondition.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: conditionColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: conditionColor, width: 1),
                  ),
                  child: Text(
                    _mlCondition,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: conditionColor,
                    ),
                  ),
                ),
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
                    "Forecasting pig temperature...",
                    style: TextStyle(fontSize: 12, color: mutedText),
                  ),
                ),
              ],
            )
          else if (_mlRecommendations.isEmpty)
            Text(
              "No recommendations at this time. Check your sensor connection.",
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.white60 : const Color(0xFF707070),
              ),
            )
          else ...[
            if (hasForecast)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Icon(Icons.thermostat, size: 14, color: conditionColor),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        "Pig temp forecast:  "
                        "${_mlForecast15!.toStringAsFixed(1)}°C in 15 min  ·  "
                        "${_mlForecast30!.toStringAsFixed(1)}°C in 30 min",
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white : Colors.black87,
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
                    Icon(Icons.arrow_right, size: 16, color: conditionColor),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        r,
                        style: TextStyle(color: mutedText, fontSize: 12),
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
                children: [
                  Icon(
                    Icons.memory,
                    size: 11,
                    color: isDark ? Colors.white30 : Colors.black26,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      _mlSyntheticOnly
                          ? "PRISM forecast model · prototype (trained on simulated data)"
                          : "PRISM forecast model · live sensor data",
                      style: TextStyle(
                        fontSize: 10,
                        color: isDark ? Colors.white30 : Colors.black38,
                      ),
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
                  fontSize: 10,
                  fontStyle: FontStyle.italic,
                  color: isDark ? Colors.white30 : Colors.black38,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
