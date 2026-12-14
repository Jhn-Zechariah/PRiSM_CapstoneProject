const { FieldValue } = require("firebase-admin/firestore");
const liveSensor = require("./live_sensor");
const { confirmedRun } = require("./sprinkler_reassessment");

const LIVE_MAX_AGE_MS = 60_000;
const DELIVERY_WINDOW_MS = 5 * 60_000;
const CLOCK_TOLERANCE_MS = 5_000;
const SEND_LEASE_MS = 75_000;
const MAX_ATTEMPTS = 3;
const EARLIEST_MS = Date.UTC(2020, 0, 1);
const RUN_ID = /^run_[0-9a-f]{16}_[0-9]{1,10}$/;

function epochMillis(seconds) {
    return Number.isSafeInteger(seconds) && seconds >= EARLIEST_MS / 1000 &&
        seconds <= 2147483647 ? seconds * 1000 : null;
}

function fresh(at, now, maxAge) {
    return Number.isFinite(at) && at <= now + CLOCK_TOLERANCE_MS && now - at < maxAge;
}

function startedSprinklerAlert(snapshot, now = Date.now()) {
    const data = snapshot?.data();
    const runId = data?.lastSprinklerRunId;
    if (data?.sprinkler !== true || data.sprinklerRunMode !== "automatic" ||
        typeof runId !== "string" || !RUN_ID.test(runId)) return null;

    const updatedAt = snapshot.updateTime?.toMillis();
    const reportedAt = epochMillis(data.sprinklerStateEpoch);
    const startedAt = epochMillis(data.sprinklerRunStartEpoch);
    if (!fresh(updatedAt, now, LIVE_MAX_AGE_MS) || !fresh(reportedAt, updatedAt, LIVE_MAX_AGE_MS) ||
        !fresh(reportedAt, now, LIVE_MAX_AGE_MS) || !fresh(startedAt, now, DELIVERY_WINDOW_MS) ||
        startedAt > reportedAt) return null;

    return {
        phase: "started",
        key: runId,
        expiresAtMs: startedAt + DELIVERY_WINDOW_MS,
        title: "Scheduled Sprinkler Started",
        body: "The sprinkler started its daily automatic run.",
    };
}

function endedSprinklerAlert(snapshot, now = Date.now()) {
    const data = snapshot?.data();
    const createdAt = snapshot?.createTime?.toMillis();
    if (data?.schemaVersion !== 2 || data.type !== "automatic" || data.startConfirmed !== true ||
        !RUN_ID.test(snapshot.id) || !Number.isSafeInteger(createdAt)) return null;
    const run = confirmedRun(snapshot.id, data, createdAt);
    const seconds = data.durationSec;
    if (!fresh(run?.endedMs, now, DELIVERY_WINDOW_MS) ||
        !Number.isSafeInteger(seconds) || seconds < 0 || seconds > 86400) return null;

    const duration = seconds < 60
        ? `${seconds} sec` : `${Math.floor(seconds / 60)} min ${seconds % 60} sec`;
    const reason = typeof data.stopReason === "string" ? data.stopReason.trim() : "";
    const stopped = reason === "Low water level"
        ? "The sprinkler stopped because the water level was low."
        : "The daily automatic sprinkler run ended.";
    const detail = reason && reason !== "Low water level" ? ` Stop reason: ${reason}.` : "";
    return {
        phase: "ended",
        key: run.id,
        expiresAtMs: run.endedMs + DELIVERY_WINDOW_MS,
        title: "Scheduled Sprinkler Ended",
        body: `${stopped} It ran for ${duration}.${detail}`,
    };
}

function skipAlert(scheduledAt, skippedAt, reason) {
    return {
        phase: "skipped",
        key: String(scheduledAt / 1000),
        expiresAtMs: skippedAt + DELIVERY_WINDOW_MS,
        title: "Scheduled Sprinkler Skipped",
        body: `Reason: ${reason}.`,
    };
}

function skippedSprinklerAlert(snapshot, now = Date.now()) {
    const data = snapshot?.data();
    const scheduledAt = data?.scheduledAt?.toMillis();
    const skippedAt = data?.skippedAt?.toMillis();
    if (!Number.isSafeInteger(scheduledAt) || scheduledAt < EARLIEST_MS ||
        scheduledAt % 60_000 !== 0 || snapshot.id !== String(scheduledAt / 1000) ||
        !fresh(skippedAt, now, DELIVERY_WINDOW_MS) || skippedAt < scheduledAt ||
        skippedAt - scheduledAt > DELIVERY_WINDOW_MS + CLOCK_TOLERANCE_MS ||
        !validSkipReason(data.reason)) return null;
    return skipAlert(scheduledAt, skippedAt, data.reason);
}

function validSkipReason(reason) {
    return typeof reason === "string" && reason.length <= 64 && reason.trim().length > 0;
}

function legacySprinklerSkipAlert(change, now = Date.now()) {
    const data = change?.after?.data();
    const epoch = Number(data?.lastScheduledSprinklerSkip);
    const scheduledAt = epochMillis(epoch);
    if (!fresh(scheduledAt, now, DELIVERY_WINDOW_MS) ||
        epoch === Number(change.before?.get("lastScheduledSprinklerSkip"))) return null;
    const reason = validSkipReason(data.lastScheduledSprinklerSkipReason)
        ? data.lastScheduledSprinklerSkipReason : "The controller skipped this run";
    return skipAlert(scheduledAt, scheduledAt, reason);
}

async function queueSprinklerAlert(adminRef, alert) {
    if (Date.now() >= alert.expiresAtMs) return;
    const outbox = adminRef.collection("sprinkler_alert_outbox").doc(`${alert.phase}_${alert.key}`);
    try {
        await outbox.create({
            ...alert,
            status: "pending",
            attempts: 0,
            createdAt: FieldValue.serverTimestamp(),
        });
    } catch (error) {
        if (error.code !== 6) throw error; // ALREADY_EXISTS: duplicate device report or trigger.
    }
}

function finalFields(status, accepted = 0) {
    return {
        status,
        acceptedDevices: accepted,
        finishedAt: FieldValue.serverTimestamp(),
        leaseUntil: FieldValue.delete(),
        ...(accepted > 0 ? { acceptedAt: FieldValue.serverTimestamp() } : {}),
    };
}

async function claimDelivery(db, adminRef, alertRef) {
    return db.runTransaction(async (transaction) => {
        const alert = (await transaction.get(alertRef)).data();
        if (alert?.status !== "pending") return null;
        const now = Date.now();
        if ((alert.leaseUntil ?? 0) > now) throw new Error("Sprinkler alert send is leased");
        if (now >= alert.expiresAtMs || alert.attempts >= MAX_ATTEMPTS) {
            transaction.update(alertRef, finalFields(now >= alert.expiresAtMs ? "expired" : "failed"));
            return null;
        }

        const account = (await transaction.get(adminRef)).data();
        if (account?.iotThresholds?.isIotEnabled !== true ||
            account.notificationPreferences?.isNotifEnabled === false) {
            transaction.update(alertRef, finalFields("suppressed"));
            return null;
        }

        if (alert.phase === "started") {
            // Read the device log itself so this also works when the log trigger
            // is delayed or there is no Ended delivery for this account.
            const [completed, live] = await Promise.all([
                transaction.get(db.doc("sprinkler_logs/" + alert.key)), liveSensor.readLiveSensor(),
            ]);
            if (completed.exists || startedSprinklerAlert(live, Date.now())?.key !== alert.key) {
                transaction.update(alertRef, finalFields("suppressed"));
                return null;
            }
        }

        const attempt = alert.attempts + 1;
        transaction.update(alertRef, { attempts: attempt, leaseUntil: Date.now() + SEND_LEASE_MS });
        return { alert, account, attempt };
    });
}

async function deliverSprinklerAlert(db, uid, alertRef, send) {
    const claim = await claimDelivery(db, db.collection("admins").doc(uid), alertRef);
    if (!claim) return null;
    const { alert, account, attempt } = claim;

    async function updateAttempt(fields) {
        await db.runTransaction(async (transaction) => {
            const current = (await transaction.get(alertRef)).data();
            if (current?.status === "pending" && current.attempts === attempt) {
                transaction.update(alertRef, fields);
            }
        });
    }

    const ttl = alert.expiresAtMs - Date.now();
    let accepted;
    try {
        // A null result means the recipient lost the farm claim.
        accepted = ttl > 0 ? await send(alert, account, ttl) : null;
    } catch (error) {
        await updateAttempt({ leaseUntil: FieldValue.delete() });
        throw error;
    }
    const status = ttl <= 0 ? "expired" : accepted === null ? "suppressed" :
        accepted > 0 ? "accepted" : "undeliverable";
    await updateAttempt(finalFields(status, accepted ?? 0));
    return { phase: alert.phase, status, accepted: accepted ?? 0 };
}

module.exports = {
    startedSprinklerAlert,
    endedSprinklerAlert,
    skippedSprinklerAlert,
    legacySprinklerSkipAlert,
    queueSprinklerAlert,
    deliverSprinklerAlert,
};
