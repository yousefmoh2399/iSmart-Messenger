const test = require("node:test");
const assert = require("node:assert/strict");

const {
  emitUpdateTelemetry,
  emitUpdatesUpdated,
  _downloadAdmission,
} = require("../src/admin/updates/update.controller");
const { recordTelemetryEntry } = require("../src/middleware/request-telemetry.middleware");
const { _presenceGrace } = require("../src/chat/sockets/chat.socket");
const { closeRedisClient } = require("../src/config/redis");
const User = require("../src/models/user.model");

test.after(async () => {
  await closeRedisClient();
});

function createMockIo() {
  const globalEmits = [];
  const roomEmits = [];
  const liveSockets = new Map();

  const buildChain = (rooms = []) => ({
    to(room) {
      return buildChain([...rooms, room]);
    },
    emit(event, payload) {
      roomEmits.push({ rooms, event, payload });
    },
  });

  return {
    globalEmits,
    roomEmits,
    sockets: { sockets: liveSockets },
    emit(event, payload) {
      globalEmits.push({ event, payload });
    },
    to(room) {
      return buildChain([room]);
    },
  };
}

test("emitUpdateTelemetry scopes update_telemetry to admin rooms and never broadcasts globally", () => {
  const io = createMockIo();
  const req = { app: { get: (k) => (k === "io" ? io : null) } };

  emitUpdateTelemetry(req, {
    action: "download_progress",
    deviceUid: "dev-1",
    progress: 50,
  });

  assert.equal(io.globalEmits.length, 0);
  assert.equal(io.roomEmits.length, 1);
  assert.deepEqual(io.roomEmits[0].rooms, ["admin:updates", "admin:monitor"]);
  assert.equal(io.roomEmits[0].event, "update_telemetry");
  assert.equal(io.roomEmits[0].payload.action, "download_progress");
  assert.equal(io.roomEmits[0].payload.progress, 50);
});

test("emitUpdatesUpdated emits updates_updated only for explicit release/job actions", () => {
  const io = createMockIo();
  const req = { app: { get: (k) => (k === "io" ? io : null) } };

  emitUpdatesUpdated(req, { action: "job_created", releaseVersion: "1.1.24" });

  assert.equal(io.globalEmits.length, 1);
  assert.equal(io.globalEmits[0].event, "updates_updated");
  assert.equal(io.globalEmits[0].payload.action, "job_created");
});

test("recordTelemetryEntry scopes api_request_telemetry strictly to admin:monitor", () => {
  const io = createMockIo();
  recordTelemetryEntry(io, {
    id: "req-1",
    method: "GET",
    path: "/api/chat/conversations",
    statusCode: 200,
  });

  assert.equal(io.globalEmits.length, 0);
  assert.equal(io.roomEmits.length, 1);
  assert.deepEqual(io.roomEmits[0].rooms, ["admin:monitor"]);
  assert.equal(io.roomEmits[0].event, "api_request_telemetry");
});

test("download admission control limits concurrent transfers per branch/subnet and globally", () => {
  _downloadAdmission.resetDownloadSlots();
  try {
    assert.equal(
      _downloadAdmission.extractBranchDownloadBucket({
        branchCode: "B105",
        clientIp: "10.10.5.12",
      }),
      "branch:B105",
    );
    assert.equal(
      _downloadAdmission.extractBranchDownloadBucket({
        branchCode: "MAIN",
        clientIp: "::ffff:192.168.44.88",
      }),
      "subnet:192.168.44",
    );

    const b1a = _downloadAdmission.tryAcquireDownloadSlot({
      branchCode: "B105",
      clientIp: "10.10.5.10",
      deviceKey: "dev-b1-1",
    });
    const b1b = _downloadAdmission.tryAcquireDownloadSlot({
      branchCode: "B105",
      clientIp: "10.10.5.11",
      deviceKey: "dev-b1-2",
    });
    assert.equal(b1a.acquired, true);
    assert.equal(b1b.acquired, false);

    // 3rd simultaneous PC from same branch must receive backoff
    const b1c = _downloadAdmission.tryAcquireDownloadSlot({
      branchCode: "B105",
      clientIp: "10.10.5.12",
      deviceKey: "dev-b1-3",
    });
    assert.equal(b1c.acquired, false);
    assert.ok(b1c.retryAfterSeconds >= 15 && b1c.retryAfterSeconds < 40);

    // Releasing one slot frees capacity immediately for that branch
    _downloadAdmission.releaseDownloadSlot(b1a.slotId);
    const b1Retry = _downloadAdmission.tryAcquireDownloadSlot({
      branchCode: "B105",
      clientIp: "10.10.5.12",
      deviceKey: "dev-b1-3",
    });
    assert.equal(b1Retry.acquired, true);

    // Same device retrying reuses its slot cleanly instead of double-counting
    const b1SameDevice = _downloadAdmission.tryAcquireDownloadSlot({
      branchCode: "B105",
      clientIp: "10.10.5.12",
      deviceKey: "dev-b1-3",
    });
    assert.equal(b1SameDevice.acquired, true);
  } finally {
    _downloadAdmission.resetDownloadSlots();
  }
});

test("presence disconnect grace cancels offline/online flap when socket reconnects quickly", async () => {
  const origUpdateOne = User.updateOne;
  User.updateOne = async () => ({ acknowledged: true });
  const io = createMockIo();
  const userId = "650000000000000000000901";

  try {
    _presenceGrace.userSockets.delete(userId);
    _presenceGrace.publishedPresenceState.delete(userId);
    _presenceGrace.cancelPendingOfflinePublish(userId);

    io.sockets.sockets.set("sock-1", { id: "sock-1" });
    _presenceGrace.registerUserSocket(userId, "sock-1");
    await _presenceGrace.publishAggregatedPresence(io, userId);

    assert.equal(io.roomEmits.length, 2); // initial presence_updated + user_online

    // Simulate VPN flap disconnect
    io.sockets.sockets.delete("sock-1");
    _presenceGrace.unregisterUserSocket(userId, "sock-1");
    _presenceGrace.scheduleOfflineGracePublish(io, userId, 80);

    // Immediately reconnect within grace window
    io.sockets.sockets.set("sock-2", { id: "sock-2" });
    _presenceGrace.registerUserSocket(userId, "sock-2");
    await _presenceGrace.publishAggregatedPresence(io, userId);

    await new Promise((r) => setTimeout(r, 120));

    // Zero additional presence events emitted (no offline/online storm)
    assert.equal(io.roomEmits.length, 2);

    // Now disconnect permanently without reconnecting
    io.sockets.sockets.delete("sock-2");
    _presenceGrace.unregisterUserSocket(userId, "sock-2");
    _presenceGrace.scheduleOfflineGracePublish(io, userId, 30);

    await new Promise((r) => setTimeout(r, 80));

    // Now offline event IS emitted cleanly once
    assert.equal(io.roomEmits.length, 4);
    assert.equal(io.roomEmits[3].event, "user_offline");
  } finally {
    _presenceGrace.cancelPendingOfflinePublish(userId);
    _presenceGrace.userSockets.delete(userId);
    _presenceGrace.publishedPresenceState.delete(userId);
    User.updateOne = origUpdateOne;
  }
});

test("locked desktop stays idle unless another device is active", async () => {
  const original = User.updateOne;
  const io = createMockIo();
  const userId = "650000000000000000000902";
  const ids = ["locked-desktop", "mobile-session"];
  User.updateOne = async () => ({ acknowledged: true });

  try {
    for (const id of ids) {
      io.sockets.sockets.set(id, { id });
      _presenceGrace.registerUserSocket(userId, id);
      _presenceGrace.socketPresence.set(id, "idle");
    }
    await _presenceGrace.publishAggregatedPresence(io, userId);
    assert.equal(_presenceGrace.publishedPresenceState.get(userId), "1:idle");

    _presenceGrace.socketPresence.set(ids[1], "online");
    await _presenceGrace.publishAggregatedPresence(io, userId);
    assert.equal(_presenceGrace.publishedPresenceState.get(userId), "1:online");

    io.sockets.sockets.delete(ids[1]);
    _presenceGrace.unregisterUserSocket(userId, ids[1]);
    await _presenceGrace.publishAggregatedPresence(io, userId);
    assert.equal(_presenceGrace.publishedPresenceState.get(userId), "1:idle");
  } finally {
    for (const id of ids) _presenceGrace.unregisterUserSocket(userId, id);
    _presenceGrace.publishedPresenceState.delete(userId);
    User.updateOne = original;
  }
});

test("an online database write cannot publish a stale status after screen lock", async () => {
  const original = User.updateOne;
  const io = createMockIo();
  const userId = "650000000000000000000903";
  const id = "desktop-during-lock";
  let releaseWrite;
  let markWriteStarted;
  const firstWrite = new Promise((resolve) => { releaseWrite = resolve; });
  const writeStarted = new Promise((resolve) => { markWriteStarted = resolve; });
  User.updateOne = async (_filter, update) => {
    if (update.$set.presenceStatus === "online") {
      markWriteStarted();
      await firstWrite;
    }
    return { acknowledged: true };
  };

  try {
    io.sockets.sockets.set(id, { id });
    _presenceGrace.registerUserSocket(userId, id);
    const online = _presenceGrace.publishAggregatedPresence(io, userId);
    await writeStarted;
    _presenceGrace.socketPresence.set(id, "idle");
    const idle = _presenceGrace.publishAggregatedPresence(io, userId);
    releaseWrite();
    await Promise.all([online, idle]);
    assert.equal(io.roomEmits.filter(({ event }) => event === "presence_updated").length, 1);
    assert.equal(_presenceGrace.publishedPresenceState.get(userId), "1:idle");
  } finally {
    releaseWrite();
    _presenceGrace.unregisterUserSocket(userId, id);
    _presenceGrace.publishedPresenceState.delete(userId);
    User.updateOne = original;
  }
});

test("createByteRateLimiter paces throughput while preserving byte-for-byte integrity", async () => {
  const { Readable } = require("stream");
  const payload = Buffer.alloc(64 * 1024, 0x5a);
  const limiter = _downloadAdmission.createByteRateLimiter(128 * 1024);
  assert.ok(limiter, "Expected transform limiter when rate > 0");
  assert.equal(_downloadAdmission.createByteRateLimiter(0), null);

  const chunks = [];
  const startedAt = Date.now();
  await new Promise((resolve, reject) => {
    Readable.from([payload])
      .pipe(limiter)
      .on("data", (chunk) => chunks.push(chunk))
      .on("end", resolve)
      .on("error", reject);
  });
  const elapsedMs = Date.now() - startedAt;
  const output = Buffer.concat(chunks);
  assert.equal(output.equals(payload), true);
  assert.ok(elapsedMs >= 150, `Expected paced stream to take >=150ms, took ${elapsedMs}ms`);
});

test("requestTelemetryMiddleware skips noisy avatar, attachment file, progress, and heartbeat routes", () => {
  const { requestTelemetryMiddleware } = require("../src/middleware/request-telemetry.middleware");
  const io = createMockIo();

  for (const skipPath of [
    "/api/users/u1/avatar",
    "/api/chat/conversations/c1/avatar",
    "/api/chat/messages/m1/test.png/file",
    "/api/updates/tasks/t1/progress",
    "/api/updates/devices/heartbeat",
  ]) {
    let calledNext = false;
    let finishedHook = null;
    requestTelemetryMiddleware(
      { path: skipPath, method: "GET", headers: {}, app: { get: () => io } },
      { statusCode: 200, on: (ev, cb) => { if (ev === "finish") finishedHook = cb; } },
      () => { calledNext = true; },
    );
    assert.equal(calledNext, true, `Expected next() on ${skipPath}`);
    assert.equal(finishedHook, null, `Expected telemetry listener NOT registered on ${skipPath}`);
  }
  assert.equal(io.roomEmits.length, 0);
});

test("heartbeat does not advertise a missing artifact or an older release", async (t) => {
  const { registerDeviceHeartbeat } = require("../src/admin/updates/update.service");
  const Device = require("../src/admin/updates/device.model");
  const Task = require("../src/admin/updates/update-task.model");
  const Release = require("../src/admin/updates/release.model");
  const device = { _id: "6500000000000000000000a1", deviceUid: "test-fleet-device",
    branchCode: "B105", platform: "desktop_windows", appVersion: "1.1.27" };
  const query = (value) => ({
    sort() { return this; },
    limit() { return this; },
    populate() { return Promise.resolve(value); },
    lean() { return Promise.resolve(value); },
  });
  t.mock.method(Device, "findOneAndUpdate", async () => device);
  t.mock.method(Task, "findOne", () => query(null));
  t.mock.method(Task, "find", () => query([]));
  const passive = { _id: "6500000000000000000000a2",
    version: "1.1.99", isEnabled: true, filePath: "not-present-in-test-artifacts.exe" };
  t.mock.method(Release, "findOne", () => query(passive));
  const actor = { id: "6500000000000000000000a3" };
  const payload = { deviceUid: device.deviceUid, appVersion: device.appVersion };
  assert.equal((await registerDeviceHeartbeat(actor, payload)).latestRelease, null);
  passive.version = "1.1.20";
  passive.externalDownloadUrl = "https://example.invalid/previous.exe";
  assert.equal((await registerDeviceHeartbeat(actor, payload)).latestRelease, null);
  passive.version = "1.1.28";
  assert.equal((await registerDeviceHeartbeat(actor, payload)).latestRelease.version, "1.1.28");
});

test("late updater progress cannot reopen an admin-cancelled task", async (t) => {
  const { reportTaskProgress } = require("../src/admin/updates/update.service");
  const Device = require("../src/admin/updates/device.model");
  const Task = require("../src/admin/updates/update-task.model");
  const deviceId = "6500000000000000000000a1";
  t.mock.method(Device, "findOne", async () => ({ _id: deviceId }));
  t.mock.method(Task, "findById", async () => ({ status: "cancelled", deviceId }));
  await assert.rejects(
    () => reportTaskProgress({ id: "6500000000000000000000a3" }, {
      deviceUid: "cancelled-device", taskId: "6500000000000000000000a4", status: "downloading",
    }),
    { statusCode: 409 },
  );
});

test("publishing a release with a missing installer stops before making a job", async (t) => {
  const { createUpdateJob } = require("../src/admin/updates/update.service");
  const Release = require("../src/admin/updates/release.model");
  const Job = require("../src/admin/updates/update-job.model");
  const create = t.mock.method(Job, "create", async () => { throw new Error("unexpected job"); });
  t.mock.method(Release, "findById", () => ({
    lean: async () => ({ isEnabled: true, filePath: "missing-rollout-installer.exe" }),
  }));
  await assert.rejects(
    () => createUpdateJob({ id: "6500000000000000000000a3" }, {
      releaseId: "6500000000000000000000a2", targetType: "all",
    }),
    { statusCode: 409 },
  );
  assert.equal(create.mock.callCount(), 0);
});
