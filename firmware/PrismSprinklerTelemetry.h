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

namespace prismSprinkler {
inline String timestamp(long epoch) {
  const time_t value = (time_t)epoch;
  struct tm utc;
  gmtime_r(&value, &utc);
  char iso[25];
  strftime(iso, sizeof(iso), "%Y-%m-%dT%H:%M:%SZ", &utc);
  return String(iso);
}
}  // namespace prismSprinkler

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

  // Keep the previous sample too: the safety task can stop the pump while
  // the main loop is taking the next reading.
  void sampled(float air, float humidity, float surface, unsigned long sampledAt) {
    samples_[1] = samples_[0];
    samples_[0] = {air, humidity, surface, sampledAt, true};
  }

  void started(bool automatic, unsigned long startMs) {
    const Sample reading = sampleAt(startMs);
    started(automatic, startMs, reading.air, reading.humidity, reading.surface);
  }

  void stopped(const char* source, unsigned long stoppedAt, unsigned long plannedMs) {
    const Sample reading = sampleAt(stoppedAt);
    ended(source, stoppedAt - startMs_, plannedMs, reading.humidity,
          millis() - stoppedAt, reading.air, reading.surface);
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
             unsigned long plannedMs, float humidity,
             unsigned long stopAgeMs = 0, float air = NAN, float surface = NAN) {
    if (!active_["id"].is<const char*>()) return;
    const bool automatic = active_["type"] == "automatic";
    const bool timedOut = strcmp(source, "max run time") == 0;
    const bool connectivityLost = strcmp(source, "wifi lost") == 0;
    const bool lowWater = strcmp(source, "low water") == 0;
    const bool invalidWater = strcmp(source, "water sensor invalid") == 0;
    const bool staleWater = strcmp(source, "water reading stale") == 0;
    const bool stoppedEarly = automatic && !timedOut && elapsedMs < plannedMs;
    const unsigned long seconds = elapsedMs / 1000UL;
    long start = active_["started"] | 0L;
    long end = clockEpoch();
    const long stopAgeSec = static_cast<long>(stopAgeMs / 1000UL);
    if (end > 0) end = end - stopAgeSec >= 1577836800L ? end - stopAgeSec : 0;

    // Only reconstruct a missing wall-clock endpoint using the measured
    // elapsed time of the same boot. During a restart both stay unknown.
    if (end == 0 && start > 0) end = start + (long)seconds;
    if (start == 0 && end > 0) start = end - (long)seconds;
    if (end > 0 && start > end) start = end - (long)seconds;
    active_["started"] = start;
    active_["ended"] = end;
    active_["durationSec"] = seconds;
    active_["status"] = connectivityLost || lowWater || invalidWater || staleWater ||
        stoppedEarly || !end ? "interrupted" : "completed";
    active_["stopReason"] = connectivityLost ? "Wi-Fi connection lost"
        : lowWater ? "Low water level"
        : invalidWater ? "Water sensor invalid"
        : staleWater ? "Water reading stale"
        : timedOut ? "Run time limit reached" : "Stop command received";
    setReading("completionAmbientTemp", air, -40, 80);
    setReading("completionHumidity", humidity, 0, 100);
    setReading("completionPigBodyTemp", surface, 0, 80);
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
      if (body.isEmpty()) {
        // The outbox cannot assign a wall-clock start after a clockless reboot.
        store_.remove(key);
        continue;
      }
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

  struct Sample {
    float air;
    float humidity;
    float surface;
    unsigned long at;
    bool captured;
  };
  Sample samples_[2]{};

  Sample sampleAt(unsigned long edge) const {
    for (const auto& sample : samples_) {
      if (sample.captured && edge - sample.at <= 30000UL) return sample;
    }
    return {NAN, NAN, NAN, 0, false};
  }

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

  static String firestoreFields(const StaticJsonDocument<640>& row) {
    const long start = row["started"] | 0L;
    const long end = row["ended"] | 0L;
    const char* status = row["status"] | "";
    if (start < 1577836800L ||
        (strcmp(status, "completed") != 0 && strcmp(status, "interrupted") != 0)) return String();

    const bool confirmedEnd = end >= start && row.containsKey("durationSec");
    const unsigned long seconds = row["durationSec"] | 0UL;
    if ((strcmp(status, "completed") == 0 && !confirmedEnd) || seconds > 86400UL) {
      return String();
    }

    StaticJsonDocument<1024> wrapped;
    JsonObject fields = wrapped.createNestedObject("fields");
    fields["schemaVersion"]["integerValue"] = "2";
    fields["type"]["stringValue"] = row["type"] == "automatic" ? "automatic" : "manual";
    fields["timestamp"]["timestampValue"] = prismSprinkler::timestamp(start);
    fields["status"]["stringValue"] = status;
    fields["startConfirmed"]["booleanValue"] = true;
    if (confirmedEnd) {
      fields["endedAt"]["timestampValue"] = prismSprinkler::timestamp(end);
      fields["durationSec"]["integerValue"] = String(seconds);
    }
    const char* const textFields[] = {"reason", "stopReason"};
    for (const char* key : textFields) {
      if (const char* value = row[key]) fields[key]["stringValue"] = value;
    }
    const char* const readings[] = {
        "ambientTemp", "ambientHumidity", "pigBodyTemp",
        "completionAmbientTemp", "completionHumidity", "completionPigBodyTemp",
    };
    for (const char* key : readings) {
      if (row[key].isNull()) fields[key]["nullValue"] = nullptr;
      else fields[key]["doubleValue"] = row[key].as<float>();
    }

    if (wrapped.overflowed()) return String();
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

// One atomic NVS row consumes the local farm day and stores its skip reason.
// Keep a two-week journal so a skip can survive both a reboot and an outage.
class PrismSprinklerScheduleJournal {
 public:
  explicit PrismSprinklerScheduleJournal(Preferences& store) : store_(store) {}

  void load(bool ready) {
    ready_ = ready;
    if (!ready_) return;
    lastDay_ = store_.getInt("lastDay", -1);  // Existing firmware's daily cutoff.
    for (unsigned int slot = 0; slot < days_; ++slot) {
      char key[8];
      slotKey(slot, key, sizeof(key));
      if (!store_.isKey(key) || store_.getBytesLength(key) != sizeof(Decision)) continue;
      auto& entry = entries_[slot];
      if (store_.getBytes(key, &entry, sizeof(entry)) != sizeof(entry)) continue;
      entry.reason[sizeof(entry.reason) - 1] = '\0';
      if (entry.day > lastDay_) lastDay_ = entry.day;
    }
  }

  bool consumed(int day) const { return day <= lastDay_; }

  bool record(int day, unsigned long occurrence, const char* reason) {
    lastDay_ = day;
    if (!ready_) return false;

    Decision entry{};
    entry.day = day;
    entry.occurrence = occurrence;
    if (reason) {
      const time_t now = time(nullptr);
      entry.skippedAt = now >= (time_t)occurrence ? (unsigned long)now : occurrence;
      snprintf(entry.reason, sizeof(entry.reason), "%s", reason);
    }

    const unsigned int slot = ((occurrence + 8UL * 3600UL) / 86400UL) % days_;
    char key[8];
    slotKey(slot, key, sizeof(key));
    if (store_.putBytes(key, &entry, sizeof(entry)) != sizeof(entry)) return false;
    entries_[slot] = entry;
    return true;
  }

  template <typename Transport>
  void flush(Transport upload) {
    if (!ready_ || time(nullptr) < 1577836800L) return;
    const unsigned long now = millis();
    if (attempted_ && now - lastAttemptMs_ < 15000UL) return;

    unsigned int selected = days_;
    for (unsigned int slot = 0; slot < days_; ++slot) {
      const auto& entry = entries_[slot];
      if (entry.skippedAt > 0 && !entry.uploaded &&
          (selected == days_ || entry.occurrence > entries_[selected].occurrence)) selected = slot;
    }
    if (selected == days_) return;
    attempted_ = true;
    lastAttemptMs_ = now;

    auto& entry = entries_[selected];
    StaticJsonDocument<320> wrapped;
    JsonObject fields = wrapped.createNestedObject("fields");
    fields["scheduledAt"]["timestampValue"] = prismSprinkler::timestamp(entry.occurrence);
    fields["skippedAt"]["timestampValue"] = prismSprinkler::timestamp(entry.skippedAt);
    fields["reason"]["stringValue"] = entry.reason;
    String body;
    serializeJson(wrapped, body);

    const int result = upload(String(entry.occurrence), body);
    if (result != 200 && result != 201 && result != 409) {
      Serial.printf("[SCHEDULE] Skip upload deferred (HTTP %d)\n", result);
      return;
    }

    // Firestore create is idempotent. If saving the receipt fails, reboot
    // can replay this same occurrence without creating a second event.
    entry.uploaded = true;
    char key[8];
    slotKey(selected, key, sizeof(key));
    if (store_.putBytes(key, &entry, sizeof(entry)) != sizeof(entry)) {
      Serial.println("[SCHEDULE] Could not save the skip upload receipt");
    }
  }

 private:
  struct Decision {
    int day = -1;
    unsigned long occurrence = 0;
    unsigned long skippedAt = 0;
    bool uploaded = false;
    char reason[65] = {};
  };

  static constexpr unsigned int days_ = 14;
  Preferences& store_;
  Decision entries_[days_];
  int lastDay_ = -1;
  bool ready_ = false;
  bool attempted_ = false;
  unsigned long lastAttemptMs_ = 0;

  static void slotKey(unsigned int slot, char* key, size_t size) {
    snprintf(key, size, "day%02u", slot);
  }
};
