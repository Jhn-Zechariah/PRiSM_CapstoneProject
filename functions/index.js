const { createHash } = require("node:crypto");
const { onSchedule } = require("firebase-functions/v2/scheduler");
const { onTaskDispatched } = require("firebase-functions/v2/tasks");
const { onDocumentWritten, onDocumentCreated } = require("firebase-functions/v2/firestore");
const { onValueWritten } = require("firebase-functions/v2/database");
const { onCall, HttpsError } = require("firebase-functions/v2/https");
const liveSensor = require("./live_sensor");
const { livePath, liveSnapshot } = liveSensor;
const { logger } = require("firebase-functions");
// Modular Admin SDK imports (the namespaced getAuth()/getFirestore()
// API was removed in firebase-admin v14).
const { initializeApp } = require("firebase-admin/app");
const { getAuth } = require("firebase-admin/auth");
const { FieldValue, getFirestore, Timestamp } = require("firebase-admin/firestore");
const { getMessaging } = require("firebase-admin/messaging");
const { getFunctions } = require("firebase-admin/functions");
const { recordCompletion, observeTelemetry } = require("./sprinkler_reassessment");
const {
    startedSprinklerAlert, endedSprinklerAlert, skippedSprinklerAlert,
    legacySprinklerSkipAlert, queueSprinklerAlert, deliverSprinklerAlert,
} = require("./sprinkler_notifications");
initializeApp();

exports.onSprinklerLogCreated = onDocumentCreated(
    { document: "sprinkler_logs/{runId}", retry: true },
    async (event) => {
        const firestore = getFirestore();
        const results = await Promise.allSettled([
            recordCompletion(firestore, event.data),
            queueSprinklerAlerts(firestore, [endedSprinklerAlert(event.data)].filter(Boolean)),
        ]);
        const errors = results.filter((result) => result.status === "rejected").map((result) => result.reason);
        if (errors.length) throw new AggregateError(errors, "Could not process sprinkler completion");
    }
);

exports.onSprinklerScheduleSkipCreated = onDocumentCreated(
    { document: "sprinkler_schedule_skips/{occurrence}", retry: true },
    async (event) => {
        const alert = skippedSprinklerAlert(event.data);
        if (alert) await queueSprinklerAlerts(getFirestore(), [alert]);
    }
);

function permanentlyInvalidToken(code) {
    return code === "messaging/invalid-registration-token" ||
        code === "messaging/registration-token-not-registered";
}

async function removeInvalidRegistrations(firestore, account, registrations, legacyToken, invalidTokens) {
    const cleanups = registrations
        .map((device) => ({ ref: device.ref, field: "token", token: device.get("token") }))
        .filter(({ token }) => invalidTokens.has(token));
    if (invalidTokens.has(legacyToken)) {
        cleanups.push({ ref: account, field: "fcmToken", token: legacyToken });
    }

    for (let offset = 0; offset < cleanups.length; offset += 100) {
        const batch = cleanups.slice(offset, offset + 100);
        await firestore.runTransaction(async (transaction) => {
            const snapshots = await transaction.getAll(...batch.map(({ ref }) => ref));
            for (const [index, { ref, field, token }] of batch.entries()) {
                // A phone may have refreshed its token while FCM was responding.
                if (snapshots[index].get(field) !== token) continue;
                if (field === "fcmToken") transaction.update(ref, { fcmToken: FieldValue.delete() });
                else transaction.delete(ref);
            }
        });
    }
}

function canRetryPush(error) {
    return ![
        "messaging/invalid-argument",
        "messaging/invalid-registration-token",
        "messaging/registration-token-not-registered",
        "messaging/mismatched-credential",
        "messaging/authentication-error",
    ].includes(error?.code);
}

async function safeSend(userId, payload, options = {}) {
    const firestore = getFirestore();
    const account = firestore.collection("admins").doc(userId);
    let accepted = 0;
    let retryableFailure = null;
    let registrations = [];
    let legacyToken;
    const invalidTokens = new Set();
    try {
        const [profile, devices] = await Promise.all([
            options.profileData !== undefined
                ? options.profileData
                : account.get().then((snapshot) => snapshot.data()),
            account.collection("notificationDevices").get(),
        ]);
        registrations = devices.docs;
        legacyToken = profile?.fcmToken;
        const tokens = new Set(registrations.map((device) => device.get("token")));
        // Older app builds still register a single token on the account.
        tokens.add(legacyToken);
        const recipients = [...tokens].filter((token) => typeof token === "string" && token.length > 0);

        for (let offset = 0; offset < recipients.length; offset += 500) {
            const batch = recipients.slice(offset, offset + 500);
            const result = await getMessaging().sendEachForMulticast({ ...payload, tokens: batch });
            accepted += result.successCount;
            for (const [index, response] of result.responses.entries()) {
                if (!response.success) {
                    if (permanentlyInvalidToken(response.error?.code)) invalidTokens.add(batch[index]);
                    if (canRetryPush(response.error)) retryableFailure = response.error ?? new Error("FCM failed");
                    logger.warn("Failed to send notification to a registered device", {
                        userId,
                        code: response.error?.code,
                    });
                }
            }
        }
        if (options.retryTransient && accepted === 0 && retryableFailure) throw retryableFailure;
        return accepted;
    } catch (error) {
        logger.error(`Failed to send notification to user ${userId}:`, error);
        if (options.retryTransient && accepted === 0 && canRetryPush(error)) throw error;
        return options.retryTransient ? accepted : 0;
    } finally {
        if (invalidTokens.size > 0) {
            try {
                await removeInvalidRegistrations(firestore, account, registrations, legacyToken, invalidTokens);
            } catch (error) {
                logger.error("Failed to remove invalid notification registrations", { userId, error });
            }
        }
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

    const pending = firestore.collection("admins").doc(userId).get()
        .then((snapshot) => snapshot.data() ?? null)
        .catch((error) => {
            cache.delete(userId);
            throw error;
        });
    cache.set(userId, pending);
    return pending;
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
async function checkDailyLowStock(firestore, medicines, adminCache) {
    logger.info("⏰ Commencing daily low stock cron check...");

    try {
        const medicinesSnapshot = await medicines;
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
                }, { profileData: userData });
            }
        }

        logger.info(`✅ Low stock check complete. ${Object.keys(userMedicinesMap).length} user(s) had low-stock items.`);
    } catch (error) {
        logger.error("💥 Low stock check error:", error);
    }
}

/**
 * Scheduled function to check expiration dates of stocks daily at 8:00 AM.
 * Notifies once per day for any stock that is expired or within 7 days of
 * expiring, batched into a single notification per user.
 */
async function checkDailyExpiration(firestore, medicines, adminCache) {
    logger.info("⏰ Commencing daily medicine expiration audit...");

    try {
        const medicinesSnapshot = await medicines;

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
                }, { profileData: userData });
                logger.info(`📩 Sent expiration alert (${alerts.length} item(s)) to user ${userId}`);
            }
        }
    } catch (error) {
        logger.error("💥 Expiration check error:", error);
    }
}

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
async function checkDailyIntakeSchedule(firestore, adminCache) {
    logger.info("⏰ Commencing daily intake schedule check...");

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
            }, { profileData: userData });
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
}

exports.dailyFarmChecks = onSchedule({
    schedule: "0 8 * * *",
    timeZone: "Asia/Manila",
}, async () => {
    const firestore = getFirestore();
    const adminCache = new Map();
    const medicines = firestore.collection("medicines").get();
    const checks = [
        ["low stock", checkDailyLowStock(firestore, medicines, adminCache)],
        ["expiration", checkDailyExpiration(firestore, medicines, adminCache)],
        ["intake", checkDailyIntakeSchedule(firestore, adminCache)],
    ];
    const results = await Promise.allSettled(checks.map(([, result]) => result));
    for (const [index, result] of results.entries()) {
        if (result.status === "rejected") {
            logger.error("Daily farm check failed", { check: checks[index][0], error: result.reason });
        }
    }
});

/**
 * Real-time trigger on live_sensor/latest. Fires whenever the ESP32 pushes
 * a new live reading. Compares surface temperature, humidity, and air temperature against each admin's saved
 * IoT thresholds (admins/{uid}.iotThresholds) and sends a push if a metric
 * is at or above its configured max.
 *
 * Each metric alerts on reaching its limit and re-arms only after the
 * reading falls to or below its recovery threshold.
 */
const TEMPERATURE_RECOVERY_C = 0.5;
const HUMIDITY_RECOVERY_POINTS = 3;

function thresholdActive(reading, limit, wasActive, margin) {
    return wasActive ? reading > limit - margin : reading >= limit;
}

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
    if (thresholds?.isIotEnabled !== true) return null;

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
        const wasOver = alertState.tempAvg === true;
        const isOver = thresholdActive(tempAvg, thresholds.maxTemp, wasOver, TEMPERATURE_RECOVERY_C);

        if (isOver && !wasOver) {
            breaches.push({
                preference: "isHighTempAlert",
                message: `Body surface temperature is ${tempAvg.toFixed(1)}°C, at or above the ${thresholds.maxTemp}°C limit.`,
            });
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
        // A newly configured limit starts its own alert cycle.
        const sameLimit = alertState.humidityLimit === thresholds.maxHumidity;
        const wasOver = sameLimit && alertState.humidity === true;
        const isOver = thresholdActive(humidity, thresholds.maxHumidity, wasOver, HUMIDITY_RECOVERY_POINTS);
        if (!sameLimit) {
            updates["iotAlertState.humidityLimit"] = thresholds.maxHumidity;
            updates["iotAlertState.humidity"] = isOver;
        }

        if (isOver && !wasOver) {
            breaches.push({
                preference: "isHighHumidityAlert",
                message: `Humidity is ${humidity.toFixed(1)}%, at or above the ${thresholds.maxHumidity}% limit.`,
            });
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
        const sameLimit = alertState.airTempLimit === thresholds.maxAirTemp;
        const wasOver = sameLimit && alertState.airTemp === true;
        const isOver = thresholdActive(airTemp, thresholds.maxAirTemp, wasOver, TEMPERATURE_RECOVERY_C);
        if (!sameLimit) {
            updates["iotAlertState.airTempLimit"] = thresholds.maxAirTemp;
        }
        if (!sameLimit || isOver !== wasOver) {
            updates["iotAlertState.airTemp"] = isOver;
        }
        if (isOver && !wasOver) {
            breaches.push({
                preference: "isHighAirTempAlert",
                message: `Air temperature is ${airTemp.toFixed(1)}°C, at or above the ${thresholds.maxAirTemp}°C limit.`,
            });
        }
    }

    return { userData, prefs, updates, breaches };
}

async function queueSprinklerAlerts(firestore, alerts, admins) {
    if (alerts.length === 0) return;
    const recipients = admins ?? await getIotAdmins(firestore);
    await Promise.all(recipients.flatMap(({ ref }) => alerts.map((alert) => queueSprinklerAlert(ref, alert))));
}

async function deliverScheduledSprinklerReminder(firestore, admin, alert) {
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

        const now = Date.now();
        const pending = state[attemptKey];
        if (now >= alert.expiresAt || (pending && pending.until > now)) return null;
        const attempt = { run: alert.run, until: now + 60_000 };
        transaction.update(admin.ref, { [attemptField]: attempt });
        return { preferences, attempt, account };
    });
    if (!claim) return;

    const { preferences, attempt, account } = claim;
    const ttl = alert.expiresAt - Date.now();
    const devices = ttl <= 0 ? 0 : await safeSend(admin.id, {
        notification: { title: alert.title, body: alert.body },
        android: {
            priority: "high",
            ttl,
            notification: {
                channelId: channelFor(preferences),
                tag: `sprinkler-${alert.phase}-${alert.run}`,
            },
        },
        data: { type: `scheduled_sprinkler_${alert.phase}` },
    }, { profileData: account });

    await firestore.runTransaction(async (transaction) => {
        const state = (await transaction.get(admin.ref)).data()?.scheduledSprinklerAlertState;
        const pending = state?.[attemptKey];
        if (pending?.run !== alert.run || pending.until !== attempt.until) return;
        const updates = { [attemptField]: FieldValue.delete() };
        if (devices > 0) updates[deliveryField] = alert.run;
        transaction.update(admin.ref, updates);
    });
    if (devices > 0) {
        logger.info("FCM accepted scheduled sprinkler alert", { phase: alert.phase, devices });
    } else {
        logger.warn("FCM did not accept sprinkler notification", { phase: alert.phase, run: alert.run });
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
const REMINDER_LOOKAHEAD_MS = 15 * 60_000;
const REMINDER_DELIVERY_WINDOW_MS = 5 * 60_000;

function scheduledReminderTasks(settings, now, horizon) {
    const run = nextScheduledSprinklerRun(settings, now);
    if (!run) return [];
    return [60, 30].map((minutes) => ({
        startsAt: run.startsAt,
        minutes,
        dueAt: run.startsAt - minutes * 60_000,
    })).filter(({ dueAt }) => dueAt >= now && dueAt <= horizon);
}

async function enqueueScheduledReminders(settings, now, horizon) {
    const queue = getFunctions().taskQueue("sendScheduledSprinklerReminder");
    await Promise.all(scheduledReminderTasks(settings, now, horizon).map(async (task) => {
        const id = createHash("sha256").update(`${task.startsAt}:${task.minutes}`).digest("hex");
        try {
            await queue.enqueue(task, { id, scheduleTime: new Date(task.dueAt) });
        } catch (error) {
            if (error.code !== "functions/task-already-exists") throw error;
        }
    }));
}

exports.scheduledSprinklerReminderCheck = onSchedule({
    schedule: "*/5 * * * *",
    timeZone: "Asia/Manila",
}, async () => {
    const config = await getFirestore().doc("sprinkler_settings/config").get();
    const now = Date.now();
    await enqueueScheduledReminders(config.data(), now, now + REMINDER_LOOKAHEAD_MS);
});

// A change between scheduler ticks can create a reminder due before the next tick.
exports.onSprinklerReminderSettingsChanged = onDocumentWritten(
    { document: "sprinkler_settings/config", retry: true },
    async (event) => {
        const before = event.data?.before?.data();
        const after = event.data?.after?.data();
        if (!after || (before?.schedule === after.schedule &&
            before?.isSprinklerAuto === after.isSprinklerAuto &&
            before?.isIotEnabled === after.isIotEnabled &&
            Object.hasOwn(before ?? {}, "maxTemp") === Object.hasOwn(after, "maxTemp"))) return;
        const now = Date.now();
        await enqueueScheduledReminders(after, now, now + REMINDER_LOOKAHEAD_MS);
    }
);

exports.sendScheduledSprinklerReminder = onTaskDispatched({
    retryConfig: { maxAttempts: 3, minBackoffSeconds: 60 },
}, async (request) => {
    const { startsAt, minutes, dueAt } = request.data ?? {};
    if (!Number.isSafeInteger(startsAt) || !Number.isSafeInteger(dueAt) ||
        (minutes !== 30 && minutes !== 60) || dueAt !== startsAt - minutes * 60_000) return;

    const now = Date.now();
    const expiresAt = dueAt + REMINDER_DELIVERY_WINDOW_MS;
    if (now < dueAt || now >= expiresAt) return;

    const firestore = getFirestore();
    const config = await firestore.doc("sprinkler_settings/config").get();
    const run = nextScheduledSprinklerRun(config.data(), dueAt);
    if (run?.startsAt !== startsAt || run.minutes !== minutes) return;
    const reminder = { ...scheduledSprinklerReminder(run), expiresAt };

    const admins = await getIotAdmins(firestore);
    await Promise.all(admins.map((admin) =>
        deliverScheduledSprinklerReminder(firestore, admin, reminder)));
});

function sprinklerNeedsLowWaterShutoff(reading) {
    return reading?.sprinkler === true && reading.waterValid !== false &&
        Number.isFinite(reading.waterPct) && reading.waterPct >= 0 && reading.waterPct <= 15;
}

async function requestLowWaterShutoff(firestore) {
    const command = firestore.collection("sprinkler_command").doc("pending");
    const waterPct = await firestore.runTransaction(async (transaction) => {
        // A delayed sensor event must not stop a later run after the tank is refilled.
        const snapshot = await liveSensor.readLiveSensor();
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

const IOT_ALERT_SAMPLE_MAX_AGE_MS = 60_000;
const IOT_ALERT_LIFETIME_MS = 5 * 60_000;
const IOT_ALERT_LEASE_MS = 75_000;
const IOT_ALERT_MAX_ATTEMPTS = 3;

function iotAlertSample(data, now) {
    const sampleMs = data?.timestamp?.toMillis?.();
    if (!Number.isSafeInteger(sampleMs) || sampleMs > now + 5_000 ||
        now - sampleMs > IOT_ALERT_SAMPLE_MAX_AGE_MS) return null;

    function reading(field, min, max) {
        const value = data[field];
        if (data[`${field}Valid`] === false) return NaN;
        const parsed = typeof value === "number" ? value :
            typeof value === "string" && value.trim() ? Number(value) : NaN;
        return Number.isFinite(parsed) && parsed >= min && parsed <= max ? parsed : NaN;
    }

    const temp = reading("pigBodyTemp", 0, 80);
    const humidity = reading("ambientHumidity", 0, 100);
    const air = reading("ambientTemp", -40, 80);
    return [temp, humidity, air].some(Number.isFinite) ? { sampleMs, temp, humidity, air } : null;
}

function evaluateIotAlert(account, sample) {
    return checkIotThresholds(account, sample.temp, sample.humidity,
        Number.isFinite(sample.temp), Number.isFinite(sample.humidity), sample.air);
}

async function claimIotCrossing(firestore, admin, sample) {
    return firestore.runTransaction(async (transaction) => {
        const [accountSnap, liveSnap] = await Promise.all([transaction.get(admin.ref), liveSensor.readLiveSensor()]);
        const account = accountSnap.data();
        if (!account) return null;

        const latest = iotAlertSample(liveSnap.data(), Date.now());
        if (!latest || latest.sampleMs !== sample.sampleMs ||
            latest.sampleMs <= (account.iotAlertState?.lastSampleMs ?? 0)) return account;

        const result = evaluateIotAlert(account, latest);
        if (!result || Object.keys(result.updates).length === 0) return account;

        transaction.update(admin.ref, {
            ...result.updates,
            "iotAlertState.lastSampleMs": latest.sampleMs,
        });
        if (result.breaches.length > 0) {
            const alert = admin.ref.collection("iot_alert_outbox").doc(String(latest.sampleMs));
            transaction.create(alert, {
                status: "pending",
                sampleMs: latest.sampleMs,
                expiresAtMs: latest.sampleMs + IOT_ALERT_LIFETIME_MS,
                createdAt: FieldValue.serverTimestamp(),
                attempts: 0,
                breaches: result.breaches,
            });
        }

        const state = { ...account.iotAlertState, lastSampleMs: latest.sampleMs };
        for (const [key, value] of Object.entries(result.updates)) {
            state[key.slice("iotAlertState.".length)] = value;
        }
        return { ...account, iotAlertState: state };
    });
}

async function deliverIotThresholdAlert(firestore, uid, alertRef) {
    const adminRef = firestore.collection("admins").doc(uid);
    const claim = await firestore.runTransaction(async (transaction) => {
        const row = (await transaction.get(alertRef)).data();
        if (row?.status !== "pending") return null;
        const now = Date.now();
        if ((row.leaseUntil ?? 0) > now) throw new Error("Threshold alert send is leased");
        if (now >= row.expiresAtMs || row.attempts >= IOT_ALERT_MAX_ATTEMPTS) {
            transaction.update(alertRef, {
                status: now >= row.expiresAtMs ? "expired" : "failed",
                finishedAt: FieldValue.serverTimestamp(),
                leaseUntil: FieldValue.delete(),
            });
            return null;
        }

        const account = await transaction.get(adminRef);
        const preferences = account.get("notificationPreferences") || {};
        const messages = row.breaches
            .filter(({ preference }) => preferences[preference] !== false)
            .map(({ message }) => message);
        if (account.get("iotThresholds.isIotEnabled") !== true ||
            preferences.isNotifEnabled === false || messages.length === 0) {
            transaction.update(alertRef, {
                status: "suppressed",
                finishedAt: FieldValue.serverTimestamp(),
                leaseUntil: FieldValue.delete(),
            });
            return null;
        }

        const attempt = row.attempts + 1;
        transaction.update(alertRef, { attempts: attempt, leaseUntil: now + IOT_ALERT_LEASE_MS });
        return { attempt, account, preferences, messages, expiresAtMs: row.expiresAtMs };
    });
    if (!claim) return;

    const allowed = await filterFarmUsers([uid]);
    const ttl = claim.expiresAtMs - Date.now();
    let status = "suppressed";
    let accepted = 0;
    if (allowed.has(uid) && ttl <= 0) {
        status = "expired";
    } else if (allowed.has(uid)) {
        accepted = await safeSend(uid, {
            notification: { title: "🌡️ IoT Threshold Alert", body: claim.messages.join(" ") },
            android: {
                priority: "high",
                ttl,
                notification: {
                    channelId: channelFor(claim.preferences, true),
                    tag: `iot-threshold-${alertRef.id}`,
                },
            },
            data: { type: "iot_threshold_alert" },
        }, { profileData: claim.account.data(), retryTransient: true });
        status = accepted > 0 ? "accepted" : "undeliverable";
    }

    await firestore.runTransaction(async (transaction) => {
        const row = (await transaction.get(alertRef)).data();
        if (row?.status !== "pending" || row.attempts !== claim.attempt) return;
        transaction.update(alertRef, {
            status,
            acceptedDevices: accepted,
            finishedAt: FieldValue.serverTimestamp(),
            ...(accepted > 0 ? { acceptedAt: FieldValue.serverTimestamp() } : {}),
            leaseUntil: FieldValue.delete(),
        });
    });
}

exports.onIotThresholdAlertCreated = onDocumentCreated({
    document: "admins/{uid}/iot_alert_outbox/{alertId}",
    retry: true,
    timeoutSeconds: 60,
}, (event) => event.data &&
    deliverIotThresholdAlert(getFirestore(), event.params.uid, event.data.ref));

exports.onSprinklerAlertCreated = onDocumentCreated({
    document: "admins/{uid}/sprinkler_alert_outbox/{alertId}",
    retry: true,
    timeoutSeconds: 60,
}, async (event) => {
    if (!event.data) return;
    const uid = event.params.uid;
    const allowed = await filterFarmUsers([uid]);
    const result = await deliverSprinklerAlert(
        getFirestore(), uid, event.data.ref, (alert, account, ttl) => {
            if (!allowed.has(uid)) return null;
            return safeSend(uid, {
                notification: { title: alert.title, body: alert.body },
                android: {
                    priority: "high",
                    ttl,
                    notification: {
                        channelId: channelFor(account.notificationPreferences ?? {}),
                        tag: `sprinkler-${alert.phase}-${alert.key}`,
                    },
                },
                data: { type: `scheduled_sprinkler_${alert.phase}` },
            }, { profileData: account, retryTransient: true });
        }
    );
    if (result?.accepted > 0) {
        logger.info("FCM accepted scheduled sprinkler alert", { phase: result.phase, devices: result.accepted });
    }
});

exports.confirmDryReassessment = onCall(async (request) => {
    if (request.auth?.token.farm !== true) throw new HttpsError("permission-denied", "Farm access required");
    const state = getFirestore().doc("sprinkler_state/reassessment");
    await getFirestore().runTransaction(async (transaction) => {
        const current = (await transaction.get(state)).data();
        const live = (await liveSensor.readLiveSensor()).data();
        const now = Date.now();
        const age = now - live?.timestamp?.toMillis();
        if (!current || current.dryConfirmedAt || current.pendingRunId || current.unloggedAt ||
            !current.reassessAt || current.reassessAt.toMillis() > now ||
            live?.sprinkler !== false || !Number.isFinite(age) || age < -5000 || age > 30000 ||
            (live.lastSprinklerRunId && live.lastSprinklerRunId !== current.runId)) {
            throw new HttpsError("failed-precondition", "Refresh sprinkler status before confirming");
        }
        transaction.update(state, { dryConfirmedAt: FieldValue.serverTimestamp() });
    });
});

exports.onRealtimeSensorUpdate = onValueWritten(
    { ref: livePath, instance: "prism-3cd2c-default-rtdb", region: "us-central1", retry: true },
    async (event) => {
        const change = {
            before: liveSnapshot(event.data.before.val()),
            after: liveSnapshot(event.data.after.val()),
        };
        const snapshot = change.after;
        const after = snapshot?.data();
        if (!after) return; // doc deleted, nothing to check

        const firestore = getFirestore();
        if (sprinklerNeedsLowWaterShutoff(after)) {
            try {
                await requestLowWaterShutoff(firestore);
            } catch (error) {
                // Another live reading will retry while the sprinkler is still running.
                logger.error("Failed to request sprinkler low-water shutoff", error);
            }
        }

        // Reuse this invocation for the countdown. A reassessment error must
        // leave the existing notification checks able to run.
        try {
            await observeTelemetry(firestore, change);
        } catch (error) {
            logger.error("Failed to update sprinkler reassessment", error);
        }

        const sample = iotAlertSample(after, Date.now());
        const sprinklerAlerts = [
            startedSprinklerAlert(snapshot),
            legacySprinklerSkipAlert(change),
        ].filter(Boolean);
        if (!sample && sprinklerAlerts.length === 0) return;

        // This runs on every ESP32 push (~8,640/day). Reading the admins on
        // every push used most of the daily Firestore read quota, so the list
        // is cached per function instance and refreshed at most once a minute.
        const cachedAdmins = await getIotAdmins(firestore);

        for (const cached of cachedAdmins) {
            if (!sample) continue;
            const candidate = evaluateIotAlert(cached.data, sample);
            if (!candidate || Object.keys(candidate.updates).length === 0) continue;

            try {
                const account = await claimIotCrossing(firestore, cached, sample);
                if (account && (account.iotAlertState?.lastSampleMs ?? 0) >=
                    (cached.data.iotAlertState?.lastSampleMs ?? 0)) {
                    cached.data = account;
                }
            } catch (error) {
                logger.error("Failed to record threshold crossing", { userId: cached.id, error });
            }
        }
        await queueSprinklerAlerts(firestore, sprinklerAlerts, cachedAdmins);
    }
);