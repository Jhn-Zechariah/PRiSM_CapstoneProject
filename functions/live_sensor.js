const { getDatabaseWithUrl } = require("firebase-admin/database");
const { Timestamp } = require("firebase-admin/firestore");

const databaseUrl = "https://prism-3cd2c-default-rtdb.firebaseio.com";
const livePath = "/live_sensor/latest";

function liveSnapshot(value) {
    const sampleMs = Date.parse(value?.timestamp);
    const fields = value && {
        ...value,
        timestamp: Number.isFinite(sampleMs) ? Timestamp.fromMillis(sampleMs) : null,
    };
    return {
        exists: !!fields,
        data: () => fields,
        get: (key) => fields?.[key],
        updateTime: Number.isSafeInteger(value?.receivedAt) ? Timestamp.fromMillis(value.receivedAt) : null,
    };
}

async function readLiveSensor() {
    const snapshot = await getDatabaseWithUrl(databaseUrl).ref(livePath).get();
    return liveSnapshot(snapshot.val());
}

module.exports = { databaseUrl, livePath, liveSnapshot, readLiveSensor };
