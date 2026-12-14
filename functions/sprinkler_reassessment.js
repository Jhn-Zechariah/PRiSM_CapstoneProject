const { Timestamp } = require("firebase-admin/firestore");
const policy = require("./sprinkler_policy.json");

const interval = policy.reassessment;
const maxMinutes = interval.highMinutes;
const minuteMs = 60_000;
const freshnessMs = policy.sensorMaxAgeSeconds * 1000;
const clockToleranceMs = 5000;
const earliestMs = Date.UTC(2020, 0, 1);

function toMillis(value) {
    const ms = value?.toMillis?.();
    return Number.isFinite(ms) && ms >= earliestMs ? ms : null;
}

function humidityMinutes(value) {
    if (!Number.isFinite(value) || value < 0 || value > 100) return null;
    if (value >= interval.highHumidity) return interval.highMinutes;
    if (value >= interval.mediumHumidity) return interval.mediumMinutes;
    return interval.lowMinutes;
}

function telemetry(data, updateTime) {
    const observedMs = toMillis(updateTime);
    const sampleMs = toMillis(data?.timestamp);
    const fresh = observedMs !== null && sampleMs !== null &&
        sampleMs <= observedMs + clockToleranceMs && observedMs - sampleMs <= freshnessMs;
    const id = data?.lastSprinklerRunId;
    const peakMs = Number.isSafeInteger(data?.sprinklerPeakHumidityEpoch)
        ? data.sprinklerPeakHumidityEpoch * 1000 : null;
    const peakIsDated = observedMs !== null && peakMs !== null &&
        peakMs >= earliestMs && peakMs <= observedMs + clockToleranceMs;
    return {
        observedMs,
        sampleMs: fresh ? sampleMs : null,
        minutes: fresh && data?.ambientHumidityValid !== false
            ? humidityMinutes(data?.ambientHumidity) : null,
        peakMs: peakIsDated ? peakMs : null,
        peakMinutes: peakIsDated ? humidityMinutes(data?.sprinklerPeakHumidity) : null,
        reportsRunLogs: data?.sprinklerTelemetryVersion === 2,
        on: typeof data?.sprinkler === "boolean" ? data.sprinkler : null,
        runId: typeof id === "string" && /^run_[0-9a-f]{16}_[0-9]+$/.test(id) ? id : null,
    };
}

function confirmedRun(id, data, createdMs) {
    const startedMs = toMillis(data.timestamp);
    const status = data.status;
    if (id.startsWith("observed_") || startedMs === null || startedMs > createdMs + clockToleranceMs) return null;
    if (data.schemaVersion === 2) {
        if (status !== "completed" && status !== "interrupted") return null;
        const end = toMillis(data.endedAt);
        const endedMs = end !== null && end >= startedMs && end <= createdMs + clockToleranceMs
            ? end : null;
        return { id, startedMs, endedMs, minutes: humidityMinutes(data.completionHumidity) };
    }
    if (status === "observed" || status === "failed" || !Number.isSafeInteger(data.durationSec) || data.durationSec < 0) return null;
    const end = toMillis(data.endedAt) ?? (data.durationSec > 0 ? startedMs + data.durationSec * 1000 : null);
    if (end === null || end < startedMs) return null;
    return { id, startedMs, endedMs: end <= createdMs + clockToleranceMs ? end : null, minutes: null };
}

function minutesObservedDuringDrying(sample, endedMs) {
    const latestAllowed = endedMs + maxMinutes * minuteMs;
    const candidate = (minutes, atMs) => atMs !== null && minutes !== null &&
        atMs >= endedMs - clockToleranceMs && atMs <= latestAllowed ? minutes : 0;
    return Math.max(candidate(sample.minutes, sample.sampleMs), candidate(sample.peakMinutes, sample.peakMs));
}

function cycleTiming(endedMs, minutes) {
    return {
        intervalMinutes: minutes,
        reassessAt: endedMs === null || minutes === null
            ? null : Timestamp.fromMillis(endedMs + minutes * minuteMs),
    };
}

function completeCycle(current, run, live) {
    const priorStart = toMillis(current.startedAt) ?? toMillis(current.observedOffAt);
    if (current.runId === run.id || (priorStart !== null && priorStart >= run.startedMs &&
        live.runId !== run.id)) return null;

    // A newer operation may have started while an older log was queued offline.
    const pendingMatches = current.pendingRunId === run.id;
    const pendingIsOlder = current.pendingRunId != null && run.endedMs !== null &&
        (toMillis(current.pendingObservedAt) ?? Infinity) <= run.endedMs;
    const pending = pendingMatches ? current.pendingMinutes : null;
    const liveMinutes = run.endedMs !== null && (live.runId === null || live.runId === run.id) &&
        !live.on ? minutesObservedDuringDrying(live, run.endedMs) : 0;
    const minutes = run.endedMs === null ? null :
        Math.max(run.minutes ?? 0, pending ?? 0, liveMinutes ?? 0) || maxMinutes;

    const lastUnlogged = toMillis(current.unloggedAt);
    return {
        runId: run.id,
        startedAt: Timestamp.fromMillis(run.startedMs),
        completedAt: run.endedMs === null ? null : Timestamp.fromMillis(run.endedMs),
        observedOffAt: null,
        ...cycleTiming(run.endedMs, minutes),
        dryConfirmedAt: null,
        ...(pendingMatches || pendingIsOlder ? { pendingRunId: null, pendingMinutes: null } : {}),
        ...(lastUnlogged !== null && run.endedMs !== null &&
            (live.runId === run.id || run.endedMs + clockToleranceMs >= lastUnlogged)
            ? { unloggedAt: null } : {}),
    };
}

function changesFromTelemetry(current, before, sample) {
    const observedMs = sample.observedMs;
    if (observedMs === null || sample.on === null) return null;

    const legacy = !sample.reportsRunLogs && sample.runId === null;
    const lastStop = toMillis(current.completedAt) ?? toMillis(current.observedOffAt);
    if (legacy && sample.sampleMs !== null && observedMs > (lastStop ?? 0) &&
        observedMs > (toMillis(current.pendingObservedAt) ?? 0)) {
        const lastOn = toMillis(current.unloggedAt);
        if (!sample.on && !before.reportsRunLogs && before.runId === null && before.on === true &&
            before.sampleMs !== null && before.sampleMs <= sample.sampleMs &&
            observedMs > before.observedMs && observedMs - before.observedMs <= freshnessMs &&
            sample.sampleMs - before.sampleMs <= freshnessMs) {
            const observedOffAt = Timestamp.fromMillis(observedMs);
            return {
                runId: "observed_" + observedMs,
                startedAt: null,
                completedAt: null,
                observedOffAt,
                ...cycleTiming(observedMs, sample.minutes ?? maxMinutes),
                unloggedAt: lastOn !== null && lastOn > observedMs ? current.unloggedAt : null,
                dryConfirmedAt: null,
            };
        }
        // A known ON with a missing or stale OFF edge cannot establish a stop time.
        const onMs = sample.on ? observedMs : before.on === true && !before.reportsRunLogs &&
            before.runId === null && before.sampleMs !== null ? before.observedMs : null;
        const continuingOn = sample.on && before.on === true && before.sampleMs !== null &&
            lastOn !== null && lastOn > (lastStop ?? 0);
        if (!continuingOn && onMs !== null && onMs > (lastStop ?? 0) && onMs > (lastOn ?? 0)) {
            return { unloggedAt: Timestamp.fromMillis(onMs), dryConfirmedAt: null };
        }
    } else if (sample.runId !== null && sample.runId !== current.runId) {
        const pendingMs = toMillis(current.pendingObservedAt) ?? 0;
        const lastKnownStart = toMillis(current.startedAt) ?? 0;
        if (observedMs < pendingMs || observedMs < lastKnownStart) return null;
        const previous = current.pendingRunId === sample.runId ? current.pendingMinutes : null;
        const minutes = Math.max(
            previous ?? 0,
            sample.on ? 0 : Math.max(sample.minutes ?? 0, sample.peakMinutes ?? 0)
        ) || null;
        if (current.pendingRunId === sample.runId && minutes === previous) return null;
        return {
            pendingRunId: sample.runId,
            pendingObservedAt: Timestamp.fromMillis(observedMs),
            pendingMinutes: minutes,
            dryConfirmedAt: null,
        };
    }

    const endedMs = lastStop;
    if (sample.on || !current.runId || endedMs === null || current.pendingRunId != null ||
        (toMillis(current.unloggedAt) ?? 0) > endedMs) return null;
    const observedMinutes = minutesObservedDuringDrying(
        current.observedOffAt && sample.sampleMs !== null
            ? { ...sample, sampleMs: observedMs }
            : sample,
        endedMs
    );
    if (observedMinutes <= current.intervalMinutes) return null;

    return { ...cycleTiming(endedMs, observedMinutes), dryConfirmedAt: null };
}

const stateRef = (db) => db.doc("sprinkler_state/reassessment");
const liveSensor = require("./live_sensor");

async function recordCompletion(db, snapshot) {
    if (!snapshot) return;
    const createdMs = toMillis(snapshot.createTime);
    const run = createdMs === null ? null : confirmedRun(snapshot.id, snapshot.data(), createdMs);
    if (!run) return;
    await db.runTransaction(async (transaction) => {
        const [state, live] = await Promise.all([transaction.get(stateRef(db)), liveSensor.readLiveSensor()]);
        const next = completeCycle(state.data() || {}, run, telemetry(live.data(), live.updateTime));
        if (!next) return;
        transaction.set(state.ref, next, { merge: true });
    });
}

async function observeTelemetry(db, change) {
    if (!change || !change.after.exists) return;
    const before = telemetry(change.before.data(), change.before.updateTime);
    const after = telemetry(change.after.data(), change.after.updateTime);
    if (after.on === before.on && after.runId === before.runId &&
        after.reportsRunLogs === before.reportsRunLogs &&
        !(after.on === true && before.sampleMs === null && after.sampleMs !== null) &&
        (after.minutes ?? 0) <= (before.minutes ?? 0) &&
        (after.peakMinutes ?? 0) <= (before.peakMinutes ?? 0)) return;

    await db.runTransaction(async (transaction) => {
        const state = await transaction.get(stateRef(db));
        const current = state.data() || {};
        const patch = changesFromTelemetry(current, before, after);
        if (!patch) return;
        if (patch.observedOffAt) {
            const logRef = db.doc("sprinkler_logs/" + patch.runId);
            if ((await transaction.get(logRef)).exists) return;
            const endedMs = patch.observedOffAt.toMillis();
            const firstOnMs = toMillis(current.unloggedAt);
            const startedMs = firstOnMs !== null &&
                firstOnMs > (toMillis(current.completedAt) ?? toMillis(current.observedOffAt) ?? 0) &&
                firstOnMs <= before.observedMs
                ? firstOnMs : before.observedMs;
            transaction.create(logRef, {
                timestamp: Timestamp.fromMillis(startedMs),
                endedAt: patch.observedOffAt,
                durationSec: Math.floor((endedMs - startedMs) / 1000),
            });
        }
        transaction.set(state.ref, patch, { merge: true });
    });
}

module.exports = { humidityMinutes, telemetry, confirmedRun, completeCycle,
    changesFromTelemetry, recordCompletion, observeTelemetry };
