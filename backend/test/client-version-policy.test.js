const assert = require("node:assert/strict");
const { once } = require("node:events");
const test = require("node:test");
const bcrypt = require("bcryptjs");
const express = require("express");
const mongoose = require("mongoose");

// The HTTP fixture uses in-process rate limiting and no workspace services.
process.env.REDIS_URL = "";

const User = require("../src/models/user.model");
const Role = require("../src/chat/models/role.model");
const AuditLog = require("../src/chat/models/audit-log.model");
const UpdateDevice = require("../src/admin/updates/device.model");
const { getVersionBlock } = require("../src/admin/updates/version-policy.service");
const { requireAuth, requireUpdateAuth } = require("../src/middleware/auth.middleware");
const { errorHandler } = require("../src/middleware/error.middleware");
const { buildToken, buildRefreshToken } = require("../src/services/auth.service");

const downloadUrl = "https://updates.example.com/windows";

test("version decisions preserve platform boundaries, admin recovery and newer versions", () => {
  const windows = { minimumVersion: "1.10.0", blockUnknown: true };
  const policies = new Map([["windows", windows]]);
  const checkWindows = (appVersion, role) => getVersionBlock(policies, {
    platform: "windows", appVersion,
  }, role);
  assert.equal(checkWindows("1.9.99"), windows);
  assert.equal(checkWindows("1.10.0-rc.1"), windows);
  assert.equal(checkWindows("1.10.0+7"), null);
  assert.equal(checkWindows("2.0.0"), null);
  assert.equal(checkWindows(null), windows);
  assert.equal(checkWindows(""), windows);
  assert.equal(checkWindows("1.0.0", "admin"), null);
  assert.equal(getVersionBlock(policies, { platform: "ios", appVersion: "1.0.0" }), null);
  assert.equal(getVersionBlock(policies, { platform: "web" }), null);
});

test("admin can enable and roll back a platform policy across login, refresh and existing sessions", async (t) => {
  const policies = new Map();
  const audit = [];
  const Policy = mongoose.model("ClientVersionPolicy");
  const password = "login-fixture-password";
  const staff = {
    _id: new mongoose.Types.ObjectId(),
    username: "staff",
    passwordHash: await bcrypt.hash(password, 4),
    role: "user",
    isActive: true,
    refreshSessions: [{
      deviceUid: "dev-old",
      platform: "windows",
      appVersion: "1.0.0",
      nonce: "current-nonce",
      previousNonce: "grace-nonce",
    }],
  };
  const delegated = { ...staff, _id: new mongoose.Types.ObjectId(),
    permissionOverrides: { canManageUpdates: true } };
  const admin = { ...staff, _id: new mongoose.Types.ObjectId(), role: "admin" };
  const users = new Map([staff, delegated, admin].map((user) => [String(user._id), user]));

  t.mock.method(Policy, "find", () => ({ lean: async () => [...policies.values()] }));
  t.mock.method(Policy, "updateOne", async ({ _id }, { $set }) => {
    policies.set(_id, { _id, ...$set });
  });
  t.mock.method(Policy, "deleteOne", async ({ _id }) => policies.delete(_id));
  t.mock.method(AuditLog, "create", async (entry) => audit.push(entry));
  t.mock.method(require("../src/config/database"), "getDatabaseStatus", () => "connected");
  t.mock.method(Role, "findOne", () => ({ lean: async () => null }));
  t.mock.method(User, "findById", (id) => ({
    select: () => ({
      lean: async () => users.get(id),
      exec: async () => users.get(id),
    }),
  }));
  t.mock.method(User, "findOne", () => ({ exec: async () => staff }));
  t.mock.method(UpdateDevice, "findOne", (filter) => ({
    select: () => ({ lean: () => ({
      exec: async () => filter.deviceUid === "dev-heartbeat" &&
        String(filter.lastKnownUserId) === String(staff._id) &&
        filter.platform === "desktop_windows" ? { appVersion: "1.4.9" } : null,
    }) }),
  }));

  const app = express();
  app.use(express.json());
  app.use("/api/admin/updates", require("../src/admin/updates/update-admin.routes"));
  app.use("/api/updates", require("../src/admin/updates/update-client.routes"));
  app.use("/api/auth", require("../src/routes/auth.routes"));
  app.get("/protected", requireAuth, (req, res) => res.sendStatus(204));
  app.get("/updater", requireUpdateAuth, (req, res) => res.sendStatus(204));
  app.use(errorHandler);

  const server = app.listen(0, "127.0.0.1");
  t.after(() => {
    server.closeAllConnections();
    server.close();
  });
  await once(server, "listening");
  const base = "http://127.0.0.1:" + server.address().port;

  const path = "/api/admin/updates/version-policies/windows";
  const token = (user) => buildToken(user, "dev-old");
  const request = (route, user, method = "GET", data, headers = {}) => fetch(base + route, {
    method,
    headers: {
      ...(user && { authorization: "Bearer " + token(user) }),
      ...(data && { "content-type": "application/json" }),
      ...headers,
    },
    body: data && JSON.stringify(data),
  });
  const policy = { enabled: true, minimumVersion: "1.5.0", downloadUrl };
  assert.equal((await request("/protected", staff)).status, 204);
  assert.equal((await request(path, delegated, "PUT", policy)).status, 403);
  assert.equal((await request(path, admin, "PUT", { ...policy, downloadUrl: "ftp://test.invalid" })).status, 400);
  assert.equal((await request(path, admin, "PUT", policy)).status, 200);

  const blocked = await request("/protected", staff);
  assert.equal(blocked.status, 426);
  const details = (await blocked.json()).details;
  assert.equal(details.code, "APP_UPDATE_REQUIRED");
  assert.equal(details.minimumVersion, "1.5.0");
  assert.equal(details.downloadUrl, downloadUrl);
  assert.equal((await request("/protected", admin)).status, 204);
  assert.equal((await request("/updater", staff)).status, 204);
  assert.equal((await request("/protected", staff, "GET", undefined, { "x-app-version": "1.5.0" })).status, 204);
  assert.equal((await request("/api/updates/version-policy/windows?version=1.4.0")).status, 426);
  assert.equal((await request("/api/updates/version-policy/android?version=1.4.0")).status, 204);

  const login = { username: staff.username, password, platform: "windows" };
  assert.equal((await request("/api/auth/login", null, "POST", {
    ...login, appVersion: "1.4.0",
  })).status, 426);
  assert.equal((await request("/api/auth/login", null, "POST", {
    ...login, deviceUid: "dev-heartbeat",
  })).status, 426);
  for (const nonce of ["current-nonce", "grace-nonce"]) {
    const refresh = { refreshToken: buildRefreshToken(staff, nonce, "dev-old") };
    assert.equal((await request("/api/auth/refresh", null, "POST", refresh)).status, 426);
  }

  assert.equal((await request(path, admin, "PUT", { ...policy, blockUnknown: true })).status, 200);
  assert.equal((await request("/api/auth/login", null, "POST", {
    ...login, deviceUid: "dev-unreported",
  })).status, 426);

  assert.equal((await request(path, admin, "PUT", { enabled: false })).status, 200);
  assert.equal((await request("/protected", staff)).status, 204);
  assert.equal((await request("/api/updates/version-policy/windows?version=1.4.0")).status, 204);
  assert.deepEqual(audit.map((entry) => entry.action), [
    "updates.version_policy.enabled",
    "updates.version_policy.enabled",
    "updates.version_policy.disabled",
  ]);
});
