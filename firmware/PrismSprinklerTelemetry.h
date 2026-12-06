#pragma once

#include <Arduino.h>
#include <ArduinoJson.h>
#include <Preferences.h>
#include <math.h>
#include <time.h>
#if __has_include(<esp_random.h>)
#include <esp_random.h>
#else
#include <esp_system.h>
#endif

// Passive reporting for one PRISM controller. The sketch owns the relays,
// timers, scheduler and network policy. This class never drives a relay.
class PrismSprinklerTelemetry {
 public:
  void begin() {
    snprintf(bootId_, sizeof(bootId_), "%08lx%08lx",
             (unsigned long)esp_random(), (unsigned long)esp_random());
    ready_ = store_.begin("prism_spray", false);
    if (!ready_) {
      Serial.println("[SPRINKLER LOG] Could not open the offline outbox");
      return;
    }
    lastId_ = store_.getString("lastId");
    loadHumidityPeak();
    const String checkpoint = store_.getString("active");
    if (checkpoint.isEmpty() || deserializeJson(active_, checkpoint)) return;

    lastId_ = active_["id"].as<String>();
    store_.putString("lastId", lastId_);
    if (!active_["status"].is<const char*>()) {
      active_["status"] = "interrupted";
      active_["stopReason"] = "Controller restarted";
    }
    // No end time or duration can be recovered from an unexpected reset.
    persistTerminal();
  }

  void started(bool automatic, unsigned long startMs,
               float air, float humidity, float surface) {
    if (active_["status"].is<const char*>()) persistTerminal();
    active_.clear();
    humidityPeak_ = -1;
    humidityPeakEpoch_ = 0;
    completionObserved_ = false;
    lastId_ = "run_" + String(bootId_) + "_" + String(++sequence_);
    active_["id"] = lastId_;
    active_["type"] = automatic ? "automatic" : "manual";
    active_["reason"] = automatic ? "Daily schedule" : "Manual control";
    active_["started"] = clockEpoch();
    setReading("ambientTemp", air, -40, 80);
    setReading("ambientHumidity", humidity, 0, 100);
    setReading("pigBodyTemp", surface, 0, 80);
    startMs_ = startMs;
    if (ready_) {
      String checkpoint;
      serializeJson(active_, checkpoint);
      if (!store_.putString("active", checkpoint) ||
          !store_.putString("lastId", lastId_)) {
        Serial.println("[SPRINKLER LOG] Could not save the active checkpoint");
      }
    }
  }

  void ended(const char* source, unsigned long elapsedMs,
             unsigned long plannedMs, float humidity) {
    if (!active_["id"].is<const char*>()) return;
    const bool automatic = active_["type"] == "automatic";
    const bool timedOut = strcmp(source, "max run time") == 0;
    const bool connectivityLost = strcmp(source, "wifi lost") == 0;
    const bool stoppedEarly = automatic && !timedOut && elapsedMs < plannedMs;
    const unsigned long seconds = elapsedMs / 1000UL;
    long start = active_["started"] | 0L;
    long end = clockEpoch();

    // Only reconstruct a missing wall-clock endpoint using the measured
    // elapsed time of the same boot. During a restart both stay unknown.
    if (end == 0 && start > 0) end = start + (long)seconds;
    if (start == 0 && end > 0) start = end - (long)seconds;
    if (end > 0 && start > end) start = end - (long)seconds;
    active_["started"] = start;
    active_["ended"] = end;
    active_["durationSec"] = seconds;
    active_["status"] = connectivityLost || stoppedEarly || !end ? "interrupted" : "completed";
    active_["stopReason"] = connectivityLost ? "Wi-Fi connection lost"
        : timedOut ? "Run time limit reached" : "Stop command received";
    setReading("completionHumidity", humidity, 0, 100);
    completionObserved_ = end > 0;
    humidityPeakEpoch_ = end;
    if (completionObserved_) saveHumidityPeak();
    persistTerminal();
  }

  // Preserve threshold crossings while either the phone or the uplink is offline.
  // Full-precision readings still feed THI. The policy's humidity bands are integer percentages.
  void observeDryingHumidity(float humidity, time_t sampledAt) {
    if (!completionObserved_ || sampledAt < humidityPeakEpoch_ ||
        !isfinite(humidity) || humidity < 0 || humidity > 100) return;
    const int wholePercent = (int)floorf(humidity);
    if (wholePercent <= humidityPeak_) return;
    humidityPeak_ = wholePercent;
    humidityPeakEpoch_ = (long)sampledAt;
    saveHumidityPeak();
  }

  void appendLive(String& json, bool firestore, bool running,
                  unsigned long limitMs) const {
    appendInteger(json, "sprinklerTelemetryVersion", ready_ ? 2 : 1, firestore);
    if (!lastId_.isEmpty()) appendString(json, "lastSprinklerRunId", lastId_, firestore);
    const long reported = clockEpoch();
    if (reported > 0) appendInteger(json, "sprinklerStateEpoch", reported, firestore);
    if (!running && humidityPeak_ >= 0) {
      appendInteger(json, "sprinklerPeakHumidity", humidityPeak_, firestore);
      appendInteger(json, "sprinklerPeakHumidityEpoch", humidityPeakEpoch_, firestore);
    }
    if (!running) return;

    appendString(json, "sprinklerRunMode", active_["type"] == "automatic" ? "automatic" : "manual", firestore);
    const long started = active_["started"] | 0L;
    if (started > 0) appendInteger(json, "sprinklerRunStartEpoch", started, firestore);
    const unsigned long elapsedMs = millis() - startMs_;
    if (started > 0 && reported >= started && elapsedMs < limitMs && limitMs > 0) {
      // Use the controller's monotonic limit, rather than the app's configured duration.
      const long end = reported + (long)((limitMs - elapsedMs + 999UL) / 1000UL);
      appendInteger(json, "sprinklerRunEndEpoch", end, firestore);
    }
  }

  // Called by the sketch only while the relay is OFF. Upload the outbox
  // independently of sensor batches so a log retry cannot block sensor sync.
  template <typename Transport>
  void flush(Transport upload) {
    if (!ready_ || clockEpoch() == 0) return;
    const unsigned long now = millis();
    if (attempted_ && now - lastAttemptMs_ < retryMs_) return;
    attempted_ = true;
    lastAttemptMs_ = now;
    if (active_["status"].is<const char*>()) persistTerminal();

    StaticJsonDocument<640> row;
    for (uint8_t slot = 0; slot <= queueSize_; ++slot) {
      char key[8];
      slotKey(slot, key, sizeof(key));
      const String saved = store_.isKey(key) ? store_.getString(key) : String();
      if (saved.isEmpty()) continue;
      if (deserializeJson(row, saved) || !row["id"].is<const char*>()) {
        Serial.println("[SPRINKLER LOG] Invalid local outbox entry");
        continue;
      }

      const String id = row["id"].as<String>();
      const String body = firestoreFields(row);
      const int result = upload(id, body);
      if (result == 200 || result == 201 || result == 409) {
        // With a deterministic document ID, a 409 is a successful replay.
        store_.remove(key);
      } else {
        Serial.printf("[SPRINKLER LOG] Upload deferred (HTTP %d)\n", result);
      }
      break;
    }
  }

 private:
  static constexpr uint8_t queueSize_ = 12;
  static constexpr unsigned long retryMs_ = 15000UL;
  Preferences store_;
  StaticJsonDocument<640> active_;
  String lastId_;
  char bootId_[17] = {};
  unsigned long sequence_ = 0;
  unsigned long startMs_ = 0;
  unsigned long lastAttemptMs_ = 0;
  bool attempted_ = false;
  bool ready_ = false;
  bool completionObserved_ = false;
  int humidityPeak_ = -1;
  long humidityPeakEpoch_ = 0;

  void saveHumidityPeak() {
    if (!ready_) return;
    store_.putString("humidityPeak",
                     lastId_ + "," + String(humidityPeak_) + "," + String(humidityPeakEpoch_));
  }

  void loadHumidityPeak() {
    if (!store_.isKey("humidityPeak")) return;
    const String saved = store_.getString("humidityPeak");
    const int first = saved.indexOf(',');
    const int second = saved.indexOf(',', first + 1);
    if (first <= 0 || second <= first || saved.substring(0, first) != lastId_) return;

    const long humidity = saved.substring(first + 1, second).toInt();
    const long epoch = saved.substring(second + 1).toInt();
    if (humidity < -1 || humidity > 100 || epoch < 1577836800) return;
    humidityPeak_ = (int)humidity;
    humidityPeakEpoch_ = epoch;
    completionObserved_ = true;
  }

  static long clockEpoch() {
    const time_t now = time(nullptr);
    return now >= 1577836800 && now <= 2147483647 ? (long)now : 0L;
  }

  static void slotKey(uint8_t slot, char* key, size_t size) {
    snprintf(key, size, "run%02u", (unsigned int)slot);
  }

  void persistTerminal() {
    if (!ready_) return;
    char available[8] = {};
    const String id = active_["id"].as<String>();
    StaticJsonDocument<640> previous;
    bool queued = false;

    for (uint8_t slot = 0; slot <= queueSize_; ++slot) {
      char key[8];
      slotKey(slot, key, sizeof(key));
      const String saved = store_.isKey(key) ? store_.getString(key) : String();
      if (saved.isEmpty()) {
        if (!available[0]) snprintf(available, sizeof(available), "%s", key);
      } else if (!deserializeJson(previous, saved) && previous["id"] == id) {
        queued = true;
        break;
      }
    }

    if (!queued) {
      if (!available[0]) {
        // Keep the last slot for the most recent cooling cycle during a long outage.
        slotKey(queueSize_, available, sizeof(available));
        Serial.println("[SPRINKLER LOG] Offline outbox full; replacing last overflow entry");
      }
      String saved;
      serializeJson(active_, saved);
      queued = store_.putString(available, saved) > 0;
    }
    if (queued) {
      store_.remove("active");
      active_.clear();
    } else {
      Serial.println("[SPRINKLER LOG] Could not write the completed run");
    }
  }

  void setReading(const char* name, float value, float low, float high) {
    if (isfinite(value) && value >= low && value <= high) active_[name] = value;
  }

  static String timestamp(long epoch) {
    const time_t value = (time_t)epoch;
    struct tm utc;
    gmtime_r(&value, &utc);
    char iso[25];
    strftime(iso, sizeof(iso), "%Y-%m-%dT%H:%M:%SZ", &utc);
    return String(iso);
  }

  static String firestoreFields(const StaticJsonDocument<640>& row) {
    StaticJsonDocument<1024> wrapped;
    JsonObject fields = wrapped.createNestedObject("fields");
    const long start = row["started"] | 0L;
    const long end = row["ended"] | 0L;
    fields["schemaVersion"]["integerValue"] = 2;
    fields["timestamp"]["timestampValue"] = timestamp(start > 0 ? start : end > 0 ? end : clockEpoch());
    fields["startConfirmed"]["booleanValue"] = start > 0;
    if (end > 0) fields["endedAt"]["timestampValue"] = timestamp(end);
    if (row.containsKey("durationSec")) fields["durationSec"]["integerValue"] = row["durationSec"].as<unsigned long>();
    for (const char* name : {"type", "status", "reason", "stopReason"}) {
      if (row.containsKey(name)) fields[name]["stringValue"] = row[name];
    }
    for (const char* name : {"ambientTemp", "ambientHumidity", "pigBodyTemp", "completionHumidity"}) {
      if (row.containsKey(name)) fields[name]["doubleValue"] = row[name];
    }
    String body;
    serializeJson(wrapped, body);
    return body;
  }

  static void appendInteger(String& target, const char* name, long value, bool firestore) {
    target += "\"";
    target += name;
    target += firestore ? "\":{\"integerValue\":\"" : "\":";
    target += String(value);
    target += firestore ? "\"}," : ",";
  }

  static void appendString(String& target, const char* name, const String& value, bool firestore) {
    target += "\"";
    target += name;
    target += firestore ? "\":{\"stringValue\":\"" : "\":\"";
    target += value;
    target += firestore ? "\"}," : "\",";
  }
};
