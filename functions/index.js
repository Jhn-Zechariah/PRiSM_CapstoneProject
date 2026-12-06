const { onSchedule } = require("firebase-functions/v2/scheduler");
const { onDocumentWritten, onDocumentCreated } = require("firebase-functions/v2/firestore");
const { logger } = require("firebase-functions");
// Modular Admin SDK imports (the namespaced getAuth()/getFirestore()
// API was removed in firebase-admin v14).
const { initializeApp } = require("firebase-admin/app");
const { getAuth } = require("firebase-admin/auth");
const { FieldValue, getFirestore, Timestamp } = require("firebase-admin/firestore");
const { getMessaging } = require("firebase-admin/messaging");
const { recordCompletion, observeTelemetry } = require("./sprinkler_reassessment");
initializeApp();

exports.onSprinklerLogCreated = onDocumentCreated(
    { document: "sprinkler_logs/{runId}", retry: true },
    (event) => recordCompletion(getFirestore(), event.data)
);

async function safeSend(userId, payload) {
    const account = getFirestore().collection("admins").doc(userId);
    try {
        const [profile, devices] = await Promise.all([
            account.get(),
            account.collection("notificationDevices").get(),
        ]);
        const tokens = new Set(devices.docs.map((device) => device.get("token")));
        // Older app builds still register a single token on the account.
        tokens.add(profile.get("fcmToken"));
        const recipients = [...tokens].filter((token) => typeof token === "string" && token.length > 0);

        let accepted = 0;
        for (let offset = 0; offset < recipients.length; offset += 500) {
            const batch = recipients.slice(offset, offset + 500);
            const result = await getMessaging().sendEachForMulticast({ ...payload, tokens: batch });
            accepted += result.successCount;
            for (const response of result.responses) {
                if (!response.success) {
                    logger.warn("Failed to send notification to a registered device", {
                        userId,
                        code: response.error?.code,
                    });
                }
            }
        }
        return accepted;
    } catch (error) {
        logger.error(`Failed to send notification to user ${userId}:`, error);
        return 0;
    }
}
function channelFor(prefs, critical = false) {
    // Critical alerts (high temp / humidity) ALWAYS play sound.
    const sound = critical || prefs.isSoundOn !== false;
    const vibrate = prefs.isVibrateOn !== false;
    const prefix = critical && sound ? "critical" : "alerts";
    return `${prefix}_${sound ? "s" : "x"}${vibrate ? "v" : "x"}`;
}

/**
 * Fetches an admin doc, using an in-memory cache map to avoid re-fetching
 * the same user document multiple times within a single function run.
 */
async function getCachedAdmin(firestore, cache, userId) {
    if (!userId) return null;
    if (cache.has(userId)) return cache.get(userId);

    const userDoc = await firestore.collection("admins").doc(userId).get();
    const userData = userDoc.exists ? userDoc.data() : null;
    cache.set(userId, userData);
    return userData;
}

// The farm runs on Philippine time (UTC+8, no daylight saving). The app
// saves dates picked on the phone as Timestamps at local midnight, which is
// 16:00 UTC of the previous day, so calendar days must be read in UTC+8.
const MANILA_OFFSET_MS = 8 * 60 * 60 * 1000;
const DAY_MS = 24 * 60 * 60 * 1000;

/** "YYYY-MM-DD" of the given instant as seen in Philippine time. */
function manilaDateStr(date) {
    return new Date(date.getTime() + MANILA_OFFSET_MS).toISOString().slice(0, 10);
}

/** The instant that Philippine-time midnight of a "YYYY-MM-DD" day begins. */
function manilaMidnight(dateStr) {
    const [year, month, day] = dateStr.split("-").map(Number);
    return new Date(Date.UTC(year, month - 1, day) - MANILA_OFFSET_MS);
}

/**
 * Returns the number of whole calendar days (Philippine time) between today
 * and a date given either as a "YYYY-MM-DD" string or a Firestore Timestamp.
 * Day counts are taken from calendar-date strings, never from raw instants,
 * so the result doesn't depend on the Cloud Functions runtime's timezone.
 *
 * Returns null if the value is missing or not a recognizable date.
 */
function daysUntil(value) {
    if (!value) return null;

    let dateStr;
    if (typeof value === "string") {
        const match = value.match(/^\d{4}-\d{2}-\d{2}/);
        if (!match) return null;
        dateStr = match[0];
    } else if (typeof value.toDate === "function") {
        dateStr = manilaDateStr(value.toDate());
    } else {
        return null;
    }

    const targetUTC = Date.parse(`${dateStr}T00:00:00Z`);
    const todayUTC = Date.parse(`${manilaDateStr(new Date())}T00:00:00Z`);

    return Math.round((targetUTC - todayUTC) / DAY_MS);
}

/**
 * Scheduled function to check stock levels daily at 8:00 AM.
 */
exports.dailyLowStockCheck = onSchedule({
    schedule: "0 8 * * *",
    timeZone: "Asia/Manila",
}, async (event) => {
    logger.info("⏰ Commencing daily low stock cron check...");
    const firestore = getFirestore();

    try {
        const medicinesSnapshot = await firestore.collection("medicines").get();
        const userMedicinesMap = {};

        medicinesSnapshot.forEach((doc) => {
            const data = doc.data();
            const totalStock = parseFloat(data.totalStock) || 0;
            const reorderLevel = parseFloat(data.reorderLevel) || 0;

            if (totalStock <= reorderLevel) {
                if (!userMedicinesMap[data.userId]) userMedicinesMap[data.userId] = [];
                userMedicinesMap[data.userId].push({ name: data.name, totalStock, unit: data.measurementUnit || data.measurement_unit || "units" });
            }
        });

        const adminCache = new Map();

        for (const userId in userMedicinesMap) {
            const userData = await getCachedAdmin(firestore, adminCache, userId);
            const prefs = userData?.notificationPreferences || {};

            if (prefs.isNotifEnabled !== false && prefs.isLowStockAlert !== false) {
                const meds = userMedicinesMap[userId];
                const bodyText = meds.length === 1
                    ? `${meds[0].name} is low on stock (${meds[0].totalStock} ${meds[0].unit} left).`
                    : `You have ${meds.length} items low on stock: ` + meds.map(m => m.name).join(", ");

                await safeSend(userId, {
                    notification: { title: "⚠️ Daily Low Stock Summary", body: bodyText },
                    android: { notification: { channelId: channelFor(prefs) } },
                    data: { type: "stock_alert" }
                });
            }
        }

        logger.info(`✅ Low stock check complete. ${Object.keys(userMedicinesMap).length} user(s) had low-stock items.`);
    } catch (error) {
        logger.error("💥 Low stock check error:", error);
    }
});

/**
 * Scheduled function to check expiration dates of stocks daily at 8:00 AM.
 * Notifies once per day for any stock that is expired or within 7 days of
 * expiring, batched into a single notification per user.
 */
exports.dailyExpirationCheck = onSchedule({
    schedule: "0 8 * * *",
    timeZone: "Asia/Manila",
}, async (event) => {
    logger.info("⏰ Commencing daily medicine expiration audit...");
    const firestore = getFirestore();

    try {
        const medicinesSnapshot = await firestore.collection("medicines").get();
        const adminCache = new Map();

        // Collect all expiration alerts per user first, then send one
        // batched notification per user instead of one per stock item.
        const userAlertsMap = {};

        for (const medDoc of medicinesSnapshot.docs) {
            const medData = medDoc.data();
            const userId = medData.userId;
            if (!userId) continue;

            const stocksSnapshot = await firestore
                .collection(`medicines/${medDoc.id}/medicine_stock`)
                .get();

            for (const stockDoc of stocksSnapshot.docs) {
                const stockData = stockDoc.data();
                if (!stockData.expiryDate) continue;

                const diffDays = daysUntil(stockData.expiryDate);
                if (diffDays === null) continue;

                let message = "";
                if (diffDays <= 0) {
                    message = `${medData.name} (Stock: ${stockData.amount}) is already expired.`;
                } else if (diffDays <= 7) {
                    message = `${medData.name} (Stock: ${stockData.amount}) is about to expire in ${diffDays} day${diffDays === 1 ? "" : "s"}.`;
                }

                if (message) {
                    if (!userAlertsMap[userId]) userAlertsMap[userId] = [];
                    userAlertsMap[userId].push({
                        message,
                        medId: medDoc.id,
                        stockId: stockDoc.id,
                    });
                }
            }
        }

        for (const userId in userAlertsMap) {
            const userData = await getCachedAdmin(firestore, adminCache, userId);
            const prefs = userData?.notificationPreferences || {};

            if (prefs.isNotifEnabled !== false && prefs.isMedExpAlert !== false) {
                const alerts = userAlertsMap[userId];
                const body = alerts.length === 1
                    ? alerts[0].message
                    : `You have ${alerts.length} stock items needing attention: ` + alerts.map(a => a.message).join(" ");

                await safeSend(userId, {
                    notification: { title: "⚠️ Expiration Alert", body },
                    android: { notification: { channelId: channelFor(prefs) } },
                    data: {
                        type: "med_exp_alert",
                        // For multi-item alerts, only the first item's ids are
                        // included; clients should treat `data` as a deep-link
                        // hint rather than the full alert payload.
                        medId: alerts[0].medId,
                        stockId: alerts[0].stockId,
                    }
                });
                logger.info(`📩 Sent expiration alert (${alerts.length} item(s)) to user ${userId}`);
            }
        }
    } catch (error) {
        logger.error("💥 Expiration check error:", error);
    }
});

/**
 * Clears nextSchedule on intakes whose scheduled day has already passed.
 * nextSchedule exists only to drive reminders; the intake record itself is
 * kept because it is the pig's medicine history.
 */
async function clearPassedSchedules(firestore, todayStart, todayStr) {
    const intakes = firestore.collectionGroup("medicine_intakes");
    const [timestampSnap, legacySnap] = await Promise.all([
        intakes.where("nextSchedule", "<", Timestamp.fromDate(todayStart)).get(),
        // Older records stored nextSchedule as a "YYYY-MM-DD" string.
        intakes.where("nextSchedule", ">=", "").where("nextSchedule", "<", todayStr).get(),
    ]);

    const writer = firestore.bulkWriter();
    let cleared = 0;
    for (const doc of [...timestampSnap.docs, ...legacySnap.docs]) {
        writer.update(doc.ref, { nextSchedule: null });
        cleared++;
    }
    await writer.close();
    logger.info(`🧹 Cleared ${cleared} passed intake schedule(s).`);
}

/**
 * Scheduled function to check Intake Schedule daily at 8:00 AM.
 * Notifies 2 days before, tomorrow (1), and today (0), then clears
 * schedules whose day has already passed.
 */
exports.dailyIntakeScheduleCheck = onSchedule({
    schedule: "0 8 * * *",
    timeZone: "Asia/Manila",
}, async (event) => {
    logger.info("⏰ Commencing daily intake schedule check...");
    const firestore = getFirestore();

    // Today .. today+2 in Philippine time, as both Timestamp bounds (current
    // records) and "YYYY-MM-DD" bounds (older records saved as strings).
    const todayStr = manilaDateStr(new Date());
    const todayStart = manilaMidnight(todayStr);
    const rangeEnd = new Date(todayStart.getTime() + 3 * DAY_MS); // exclusive
    const rangeEndStr = manilaDateStr(new Date(rangeEnd.getTime() - DAY_MS));

    try {
        const intakes = firestore.collectionGroup("medicine_intakes");
        const [timestampSnap, legacySnap] = await Promise.all([
            intakes
                .where("nextSchedule", ">=", Timestamp.fromDate(todayStart))
                .where("nextSchedule", "<", Timestamp.fromDate(rangeEnd))
                .get(),
            intakes
                .where("nextSchedule", ">=", todayStr)
                .where("nextSchedule", "<=", rangeEndStr)
                .get(),
        ]);

        const pigCache = new Map();
        const adminCache = new Map();

        for (const doc of [...timestampSnap.docs, ...legacySnap.docs]) {
            const data = doc.data();
            if (!data.nextSchedule || !data.pigId) continue;
            if (data.status === "Discontinued") continue;

            const diffDays = daysUntil(data.nextSchedule);
            if (diffDays === null) continue;

            // Notifies: today (0), tomorrow (1), and 2 days before (2)
            if (diffDays !== 0 && diffDays !== 1 && diffDays !== 2) continue;

            let pigData = pigCache.get(data.pigId);
            if (pigData === undefined) {
                const pigDoc = await firestore.collection("pigs").doc(data.pigId).get();
                pigData = pigDoc.exists ? pigDoc.data() : null;
                pigCache.set(data.pigId, pigData);
            }

            const userId = pigData?.userId;
            if (!userId) continue;

            // Format: 'Breed | DisplayID'
            const pigDisplayName = pigData ? `${pigData.breed} | ${pigData.displayId}` : "Unknown Pig";

            const userData = await getCachedAdmin(firestore, adminCache, userId);
            const prefs = userData?.notificationPreferences || {};

            if (prefs.isNotifEnabled === false || prefs.isVaxSchedAlert === false) {
                continue;
            }

            let title = "💊 Intake Schedule Alert";
            let body = "";

            if (diffDays === 0) {
                title = "💊 Intake Schedule Today";
                body = `Time for ${data.medName} for pig ${pigDisplayName}.`;
            } else if (diffDays === 1) {
                title = "💊 Intake Schedule Tomorrow";
                body = `${data.medName} for pig ${pigDisplayName} is scheduled for tomorrow.`;
            } else {
                body = `${data.medName} for pig ${pigDisplayName} is scheduled in 2 days.`;
            }

            await safeSend(userId, {
                notification: { title, body },
                android: { notification: { channelId: channelFor(prefs) } },
                data: { type: "vax_alert", pigId: data.pigId }
            });
        }
    } catch (error) {
        logger.error("💥 Intake check error:", error);
    }

    // Separate try so a failed reminder run never blocks the cleanup.
    try {
        await clearPassedSchedules(firestore, todayStart, todayStr);
    } catch (error) {
        logger.error("💥 Passed schedule cleanup error:", error);
    }
});

/**
 * Real-time trigger on live_sensor/latest. Fires whenever the ESP32 pushes
 * a new live reading. Compares surface temperature, humidity, and air temperature against each admin's saved
 * IoT thresholds (admins/{uid}.iotThresholds) and sends a push if a metric
 * is at or above its configured max.
 *
 * Debounce: each admin doc tracks `iotAlertState.{tempAvg|humidity|airTemp}` as a
 * boolean "currently over threshold" flag. A notification is only sent on
 * the transition from false -> true, so the user gets one alert when the
 * limit is first breached instead of one every time live_sensor updates
 * (which can be as often as every few seconds). The flag resets to false
 * once the reading drops back under the threshold, re-arming the alert
 * for the next breach.
 */
const IOT_ADMINS_CACHE_MS = 60 * 1000;
let iotAdminsCache = null; // { fetchedAt, admins: [{ id, ref, data }] }

/**
 * Returns the subset of uids whose Firebase Auth account has the custom
 * claim farm=true (set with functions/scripts/setUserClaim.js). Only those
 * accounts may see sensor data, so only they receive IoT alerts, which
 * contain live readings. getUsers() accepts at most 100 identifiers per call.
 */
async function filterFarmUsers(uids) {
    const allowed = new Set();
    for (let i = 0; i < uids.length; i += 100) {
        const result = await getAuth().getUsers(uids.slice(i, i + 100).map((uid) => ({ uid })));
        for (const u of result.users) {
            if (u.customClaims && u.customClaims.farm === true) allowed.add(u.uid);
        }
    }
    return allowed;
}

/**
 * Farm accounts with IoT alerts on, cached per function instance for one
 * minute. The app always writes isIotEnabled together with the thresholds.
 */
async function getIotAdmins(firestore) {
    const now = Date.now();
    if (iotAdminsCache && now - iotAdminsCache.fetchedAt < IOT_ADMINS_CACHE_MS) {
        return iotAdminsCache.admins;
    }
    const snapshot = await firestore
        .collection("admins")
        .where("iotThresholds.isIotEnabled", "==", true)
        .get();
    const farmUids = await filterFarmUsers(snapshot.docs.map((d) => d.id));
    iotAdminsCache = {
        fetchedAt: now,
        admins: snapshot.docs
            .filter((d) => farmUids.has(d.id))
            .map((d) => ({ id: d.id, ref: d.ref, data: d.data() })),
    };
    return iotAdminsCache.admins;
}

/**
 * Compares one live reading with an admin's thresholds. Returns null when
 * the admin should not be alerted at all, otherwise the alert-state
 * updates to write and the breach messages to send.
 */
function checkIotThresholds(userData, tempAvg, humidity, hasTemp, hasHumidity, airTemp) {
    const thresholds = userData.iotThresholds;
    if (!thresholds || thresholds.isIotEnabled === false) return null;

    const prefs = userData.notificationPreferences || {};
    if (prefs.isNotifEnabled === false) return null;

    const alertState = userData.iotAlertState || {};
    const updates = {};
    const breaches = [];

    // --- Temperature check ---
    if (
        hasTemp &&
        typeof thresholds.maxTemp === "number" &&
        prefs.isHighTempAlert !== false
    ) {
        const isOver = tempAvg >= thresholds.maxTemp;
        const wasOver = alertState.tempAvg === true;

        if (isOver && !wasOver) {
            breaches.push(
                `Body surface temperature is ${tempAvg.toFixed(1)}°C, at or above the ${thresholds.maxTemp}°C limit.`
            );
        }
        if (isOver !== wasOver) {
            updates["iotAlertState.tempAvg"] = isOver;
        }
    }

    // --- Humidity check ---
    if (
        hasHumidity &&
        typeof thresholds.maxHumidity === "number" &&
        prefs.isHighHumidityAlert !== false
    ) {
        const isOver = humidity >= thresholds.maxHumidity;
        // A newly configured limit starts its own alert cycle.
        const sameLimit = alertState.humidityLimit === thresholds.maxHumidity;
        const wasOver = sameLimit && alertState.humidity === true;
        if (!sameLimit) {
            updates["iotAlertState.humidityLimit"] = thresholds.maxHumidity;
            updates["iotAlertState.humidity"] = isOver;
        }

        if (isOver && !wasOver) {
            breaches.push(
                `Humidity is ${humidity.toFixed(1)}%, at or above the ${thresholds.maxHumidity}% limit.`
            );
        }
        if (isOver !== wasOver) {
            updates["iotAlertState.humidity"] = isOver;
        }
    }

    if (
        Number.isFinite(airTemp) &&
        Number.isFinite(thresholds.maxAirTemp) &&
        prefs.isHighAirTempAlert !== false
    ) {
        const isOver = airTemp >= thresholds.maxAirTemp;
        const sameLimit = alertState.airTempLimit === thresholds.maxAirTemp;
        const wasOver = sameLimit && alertState.airTemp === true;
        if (!sameLimit) {
            updates["iotAlertState.airTempLimit"] = thresholds.maxAirTemp;
        }
        if (!sameLimit || isOver !== wasOver) {
            updates["iotAlertState.airTemp"] = isOver;
        }
        if (isOver && !wasOver) {
            breaches.push(
                `Air temperature is ${airTemp.toFixed(1)}°C, at or above the ${thresholds.maxAirTemp}°C limit.`
            );
        }
    }

    return { userData, prefs, updates, breaches };
}

function scheduledSprinklerAlerts(before, after) {
    const alerts = [];
    const started = after.lastScheduledSprinklerStart;
    const ended = after.lastScheduledSprinklerEnd;

    if (Number.isSafeInteger(started) && started > 0 && started !== before.lastScheduledSprinklerStart) {
        alerts.push({
            run: started,
            phase: "started",
            title: "Scheduled Sprinkler Started",
            body: "The sprinkler started its daily automatic run.",
        });
    }

    if (Number.isSafeInteger(ended) && ended > 0 && ended !== before.lastScheduledSprinklerEnd) {
        const seconds = after.lastScheduledSprinklerDurationSec;
        const duration = Number.isSafeInteger(seconds) && seconds >= 0
            ? ` It ran for ${Math.floor(seconds / 60)} min ${seconds % 60} sec.`
            : "";
        alerts.push({
            run: ended,
            phase: "ended",
            title: "Scheduled Sprinkler Ended",
            body: `The daily automatic sprinkler run ended.${duration}`,
        });
    }

    return alerts;
}

async function sendScheduledSprinklerAlerts(firestore, admin, alerts) {
    for (const alert of alerts) {
        const deliveryField = `scheduledSprinklerAlertState.${alert.phase}`;
        const attemptKey = `${alert.phase}Attempt`;
        const attemptField = `scheduledSprinklerAlertState.${attemptKey}`;
        const claim = await firestore.runTransaction(async (transaction) => {
            const account = (await transaction.get(admin.ref)).data();
            const preferences = account?.notificationPreferences || {};
            if (account?.iotThresholds?.isIotEnabled !== true || preferences.isNotifEnabled === false) {
                return null;
            }
            const state = account.scheduledSprinklerAlertState || {};
            if (alert.run <= (state[alert.phase] || 0)) return null;
            // Suppress a late start event if this run's end was already processed.
            if (alert.phase === "started" && alert.run <= (state.ended || 0)) return null;
            if (alert.expiresAt === undefined) {
                transaction.update(admin.ref, { [deliveryField]: alert.run });
                return { preferences };
            }

            const now = Date.now();
            const pending = state[attemptKey];
            if (now >= alert.expiresAt || (pending && pending.until > now)) return null;

            // Claim an attempt so concurrent scheduler invocations cannot send the same alert.
            // A later tick can retry if FCM fails or the invocation stops mid-send.
            const attempt = { run: alert.run, until: now + 60_000 };
            transaction.update(admin.ref, { [attemptField]: attempt });
            return { preferences, attempt };
        });
        if (claim === null) continue;

        const { preferences, attempt } = claim;
        const android = { notification: { channelId: channelFor(preferences) } };
        if (attempt) {
            android.priority = "high";
            android.ttl = Math.max(0, alert.expiresAt - Date.now());
            android.notification.tag = `sprinkler-${alert.phase}-${alert.run}`;
        }
        const devices = android.ttl === 0 ? 0 : await safeSend(admin.id, {
            notification: { title: alert.title, body: alert.body },
            android,
            data: { type: `scheduled_sprinkler_${alert.phase}` },
        });
        if (devices > 0) {
            logger.info("FCM accepted scheduled sprinkler alert", { phase: alert.phase, devices });
        }
        if (attempt) {
            await firestore.runTransaction(async (transaction) => {
                const state = (await transaction.get(admin.ref)).data()?.scheduledSprinklerAlertState;
                const pending = state?.[attemptKey];
                if (pending?.run !== alert.run || pending.until !== attempt.until) return;
                const updates = { [attemptField]: FieldValue.delete() };
                if (devices > 0) updates[deliveryField] = alert.run;
                transaction.update(admin.ref, updates);
            });
            if (devices === 0) {
                logger.warn("FCM did not accept sprinkler pause notification", { phase: alert.phase, run: alert.run });
            }
        }
    }
}

function nextScheduledSprinklerRun(settings, scheduledAt) {
    if (settings?.isIotEnabled !== true || settings.isSprinklerAuto !== true ||
        !Object.hasOwn(settings, "maxTemp") || !Number.isFinite(scheduledAt)) {
        return null;
    }
    const schedule = settings.schedule;
    if (typeof schedule !== "string") return null;
    const match = /^(0?[1-9]|1[0-2]):([0-5]\d)\s+(AM|PM)$/i.exec(schedule.trim());
    if (!match) return null;

    const clockMinute = (Number(match[1]) % 12 + (match[3].toUpperCase() === "PM" ? 12 : 0)) * 60
        + Number(match[2]);
    const minuteMs = 60000;
    const tick = Math.floor(scheduledAt / minuteMs) * minuteMs;
    const manilaMs = tick + MANILA_OFFSET_MS;
    const dayStart = Math.floor(manilaMs / DAY_MS) * DAY_MS - MANILA_OFFSET_MS;
    let startsAt = dayStart + clockMinute * minuteMs;
    if (startsAt <= tick) startsAt += DAY_MS;
    const minutes = (startsAt - tick) / minuteMs;
    return { startsAt, minutes, schedule };
}

function scheduledSprinklerReminder(run) {
    const { startsAt, minutes, schedule } = run;
    if (minutes !== 60 && minutes !== 30) return null;

    const lead = minutes === 60 ? "1 Hour" : "30 Minutes";
    return {
        run: startsAt / 1000,
        phase: minutes === 60 ? "reminder60" : "reminder30",
        title: `Scheduled Sprinkler in ${lead}`,
        body: `Due at ${schedule}. Run depends on pig temperature.`,
    };
}

const SPRINKLER_READING_MAX_AGE_MS = 60_000;
const SPRINKLER_CATCHUP_MS = 5 * 60_000;
const SPRINKLER_CLOCK_BUFFER_MS = 60_000;
const SPRINKLER_RESTORED_ALERT_WINDOW_MS = 5 * 60_000;

function sprinklerResumeAt(startsAt) {
    // The deployed ESP32 accepts starts in the scheduled minute and the four
    // following minutes. Allow one more minute for clock differences.
    return startsAt + SPRINKLER_CATCHUP_MS + SPRINKLER_CLOCK_BUFFER_MS;
}

async function requestScheduledSprinklerSkip(firestore, config, pauseRef, scheduledAt) {
    const sensor = firestore.collection("live_sensor").doc("latest");
    return firestore.runTransaction(async (transaction) => {
        const [configSnapshot, pauseSnapshot] = await transaction.getAll(config, pauseRef);
        const settings = configSnapshot.data();
        const currentPause = pauseSnapshot.data();
        const run = nextScheduledSprinklerRun(settings, scheduledAt);
        if (settings?.scheduledSprinklerPause || run?.minutes !== 5 ||
            !Number.isFinite(settings.maxTemp) || Date.now() >= run.startsAt ||
            (currentPause && (!currentPause.restoredAt || currentPause.startsAt === run.startsAt))) {
            return null;
        }

        const reading = (await transaction.get(sensor)).data();
        const age = Date.now() - reading?.timestamp?.toMillis?.();
        if (reading?.pigBodyTempValid === false || !Number.isFinite(reading?.pigBodyTemp) ||
            !Number.isFinite(age) || age < 0 || age > SPRINKLER_READING_MAX_AGE_MS ||
            reading.pigBodyTemp >= settings.maxTemp || Date.now() >= run.startsAt) {
            return null;
        }

        const pause = {
            schedule: run.schedule,
            startsAt: run.startsAt,
            durationMins: settings.durationMins ?? null,
            maxTemp: settings.maxTemp,
            resumeAt: sprinklerResumeAt(run.startsAt),
        };
        // Keep server-only metadata out of the ESP32's fixed-size JSON config.
        transaction.update(config, { isSprinklerAuto: false });
        transaction.set(pauseRef, pause);
        return pause;
    });
}

function sprinklerPauseMatches(settings, pause) {
    return settings?.isIotEnabled === true && settings.isSprinklerAuto === false &&
        settings.schedule === pause.schedule && (settings.durationMins ?? null) === pause.durationMins &&
        settings.maxTemp === pause.maxTemp;
}

async function advanceScheduledSprinklerPause(firestore, config, pauseRef) {
    return firestore.runTransaction(async (transaction) => {
        const [configSnapshot, pauseSnapshot] = await transaction.getAll(config, pauseRef);
        const settings = configSnapshot.data();
        const legacy = settings?.scheduledSprinklerPause;
        let pause = pauseSnapshot.data();
        const configUpdates = {};

        if (legacy) {
            // Recover a pause created by the previous function before deployment.
            const duration = Number.isInteger(legacy.durationMins) && legacy.durationMins > 0
                ? legacy.durationMins
                : 5;
            const startsAt = legacy.resumeAt - (duration + 1) * 60_000;
            pause = { ...legacy, startsAt, resumeAt: Math.max(legacy.resumeAt, sprinklerResumeAt(startsAt)) };
            configUpdates.scheduledSprinklerPause = FieldValue.delete();
        }
        if (!pause || pause.restoredAt) return pause;

        if (!sprinklerPauseMatches(settings, pause)) {
            transaction.delete(pauseRef);
            if (legacy) transaction.update(config, configUpdates);
            return null;
        }

        const now = Date.now();
        if (now >= pause.resumeAt) {
            transaction.update(config, { ...configUpdates, isSprinklerAuto: true });
            const restored = { ...pause, restoredAt: now };
            transaction.set(pauseRef, restored);
            return restored;
        }
        if (legacy) {
            transaction.update(config, configUpdates);
            transaction.set(pauseRef, pause);
        }
        return pause;
    });
}

function sprinklerPauseAlert(pause) {
    const restored = pause.restoredAt !== undefined;
    const expiresAt = restored ? pause.restoredAt + SPRINKLER_RESTORED_ALERT_WINDOW_MS : pause.startsAt;
    if (Date.now() >= expiresAt) return null;

    return {
        run: pause.startsAt / 1000,
        expiresAt,
        phase: restored ? "auto_resumed" : "skip_requested",
        title: restored ? "Automatic Sprinkler Back On" : "Sprinkler Skip Requested",
        body: restored
            ? "Automatic mode is on for the next scheduled run."
            : `${pause.schedule} run paused. Pig temperature is below the limit.`,
    };
}

exports.scheduledSprinklerReminderCheck = onSchedule({
    schedule: "* * * * *",
    timeZone: "Asia/Manila",
}, async (event) => {
    const firestore = getFirestore();
    const config = firestore.collection("sprinkler_settings").doc("config");
    const pauseRef = firestore.collection("sprinkler_automation").doc("scheduled_pause");
    const [configSnapshot, pauseSnapshot] = await firestore.getAll(config, pauseRef);
    const settings = configSnapshot.data();
    let pause = pauseSnapshot.data();
    if (settings?.scheduledSprinklerPause || (pause && !pause.restoredAt &&
        (Date.now() >= pause.resumeAt || !sprinklerPauseMatches(settings, pause)))) {
        pause = await advanceScheduledSprinklerPause(firestore, config, pauseRef);
    }

    const alerts = [];
    const scheduledAt = Date.parse(event.scheduleTime);
    const run = nextScheduledSprinklerRun(settings, scheduledAt);
    if (run && Date.now() < run.startsAt) {
        if (run.minutes === 5) {
            const requested = await requestScheduledSprinklerSkip(firestore, config, pauseRef, scheduledAt);
            if (requested) pause = requested;
        } else {
            const reminder = scheduledSprinklerReminder(run);
            if (reminder) alerts.push(reminder);
        }
    }

    if (pause) {
        const alert = sprinklerPauseAlert(pause);
        if (alert) alerts.push(alert);
    }
    if (alerts.length === 0) return;

    const admins = await getIotAdmins(firestore);
    if (admins.length === 0 && alerts.some((alert) => alert.expiresAt !== undefined)) {
        logger.warn("No eligible farm accounts for sprinkler pause notification");
    }
    await Promise.all(admins.map((admin) => sendScheduledSprinklerAlerts(firestore, admin, alerts)));
});

function sprinklerNeedsLowWaterShutoff(reading) {
    return reading?.sprinkler === true && reading.waterValid !== false &&
        Number.isFinite(reading.waterPct) && reading.waterPct >= 0 && reading.waterPct <= 15;
}

async function requestLowWaterShutoff(firestore, sensorRef) {
    const command = firestore.collection("sprinkler_command").doc("pending");
    const waterPct = await firestore.runTransaction(async (transaction) => {
        // A delayed sensor event must not stop a later run after the tank is refilled.
        const snapshot = await transaction.get(sensorRef);
        const reading = snapshot.data();
        const age = Date.now() - snapshot.updateTime?.toMillis();
        if (!sprinklerNeedsLowWaterShutoff(reading) || !Number.isFinite(age) ||
            age < 0 || age > SPRINKLER_READING_MAX_AGE_MS) {
            return null;
        }

        if ((await transaction.get(command)).get("state") === "off") return null;
        transaction.set(command, { state: "off" }, { merge: true });
        return reading.waterPct;
    });
    if (waterPct !== null) logger.info("Requested sprinkler shutoff for low water", { waterPct });
}

exports.onLiveSensorUpdate = onDocumentWritten(
    "live_sensor/latest",
    async (event) => {
        const snapshot = event.data?.after;
        const after = snapshot?.data();
        if (!after) return; // doc deleted, nothing to check

        const firestore = getFirestore();
        if (sprinklerNeedsLowWaterShutoff(after)) {
            try {
                await requestLowWaterShutoff(firestore, snapshot.ref);
            } catch (error) {
                // Another live reading will retry while the sprinkler is still running.
                logger.error("Failed to request sprinkler low-water shutoff", error);
            }
        }

        // Reuse this invocation for the countdown. A reassessment error must
        // leave the existing notification checks able to run.
        try {
            await observeTelemetry(firestore, event.data);
        } catch (error) {
            logger.error("Failed to update sprinkler reassessment", error);
        }

        // Field names as written by the ESP32 firmware. A reading flagged
        // invalid (sensor read failed) is treated as missing.
        const tempAvg = after.pigBodyTempValid === false ? NaN : parseFloat(after.pigBodyTemp);
        const humidity = after.ambientHumidityValid === false ? NaN : parseFloat(after.ambientHumidity);

        const hasTemp = !Number.isNaN(tempAvg);
        const hasHumidity = !Number.isNaN(humidity);
        const airTemp = after.ambientTempValid === false ? NaN : parseFloat(after.ambientTemp);
        const hasReading = hasTemp || hasHumidity || Number.isFinite(airTemp);
        const sprinklerAlerts = scheduledSprinklerAlerts(event.data?.before?.data() || {}, after);
        if (!hasReading && sprinklerAlerts.length === 0) return;

        // This runs on every ESP32 push (~8,640/day). Reading the admins on
        // every push used most of the daily Firestore read quota, so the list
        // is cached per function instance and refreshed at most once a minute.
        const cachedAdmins = await getIotAdmins(firestore);

        for (const cached of cachedAdmins) {
            if (sprinklerAlerts.length > 0) {
                try {
                    await sendScheduledSprinklerAlerts(firestore, cached, sprinklerAlerts);
                } catch (error) {
                    logger.error("Failed to process scheduled sprinkler alert", error);
                }
            }
            if (!hasReading) continue;

            const userId = cached.id;
            let result = checkIotThresholds(cached.data, tempAvg, humidity, hasTemp, hasHumidity, airTemp);
            if (!result) continue;

            // Only when an alert state is about to change: re-read this admin
            // fresh, so a stale cache can never send a duplicate alert or
            // use thresholds that were just changed in the app.
            if (Object.keys(result.updates).length > 0) {
                const fresh = await cached.ref.get();
                if (!fresh.exists) continue;
                cached.data = fresh.data();
                result = checkIotThresholds(cached.data, tempAvg, humidity, hasTemp, hasHumidity, airTemp);
                if (!result) continue;
            }

            const { userData, prefs, updates, breaches } = result;

            // Persist the new debounce state regardless of whether we send,
            // so "over" / "under" transitions stay accurate going forward.
            if (Object.keys(updates).length > 0) {
                await cached.ref.update(updates);
                // Keep the cached copy in step with what was just written.
                const state = { ...(cached.data.iotAlertState || {}) };
                if ("iotAlertState.tempAvg" in updates) state.tempAvg = updates["iotAlertState.tempAvg"];
                if ("iotAlertState.humidity" in updates) state.humidity = updates["iotAlertState.humidity"];
                if ("iotAlertState.humidityLimit" in updates) {
                    state.humidityLimit = updates["iotAlertState.humidityLimit"];
                }
                if ("iotAlertState.airTemp" in updates) state.airTemp = updates["iotAlertState.airTemp"];
                if ("iotAlertState.airTempLimit" in updates) {
                    state.airTempLimit = updates["iotAlertState.airTempLimit"];
                }
                cached.data = { ...cached.data, iotAlertState: state };
            }

            if (breaches.length === 0) continue;

            const body = breaches.length === 1
                ? breaches[0]
                : breaches.join(" ");

            const sent = await safeSend(userId, {
                notification: { title: "🌡️ IoT Threshold Alert", body },
                android: { notification: { channelId: channelFor(prefs, true) } },
                data: { type: "iot_threshold_alert" },
            });

            if (sent > 0) {
                logger.info("FCM accepted IoT threshold alert", { userId, devices: sent });
            }
        }
    }
);