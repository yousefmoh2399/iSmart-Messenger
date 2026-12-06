const assert = require("node:assert/strict");
const { once } = require("node:events");
const test = require("node:test");
const bcrypt = require("bcryptjs");
const fs = require("node:fs/promises");
const os = require("node:os");
const pathTools = require("node:path");
const express = require("express");
const mongoose = require("mongoose");

// The HTTP fixture uses in-process rate limiting and no workspace services.
process.env.REDIS_URL = "";

const User = require("../src/models/user.model");
const Role = require("../src/chat/models/role.model");
const AuditLog = require("../src/chat/models/audit-log.model");
const UpdateDevice = require("../src/admin/updates/device.model");
const UpdateRelease = require("../src/admin/updates/release.model");
const { getVersionBlock, versionFromElectronAgent } = require("../src/admin/updates/version-policy.service");
const { requireAuth, requireUpdateAuth } = require("../src/middleware/auth.middleware");
const { errorHandler } = require("../src/middleware/error.middleware");
const { buildToken, buildRefreshToken } = require("../src/services/auth.service");

const downloadUrl = "https://updates.example.com/windows";

test("version decisions preserve platform boundaries and allow supported versions", () => {
  const windows = { minimumVersion: "1.10.0", blockUnknown: true };
  const policies = new Map([["windows", windows]]);
  const checkWindows = (appVersion) => getVersionBlock(policies, {
    platform: "windows", appVersion,
  });
  assert.equal(checkWindows("1.9.99"), windows);
  assert.equal(checkWindows("1.10.0-rc.1"), windows);
  assert.equal(checkWindows("1.10.0+7"), null);
  assert.equal(checkWindows("2.0.0"), null);
  assert.equal(checkWindows(null), windows);
  assert.equal(checkWindows(""), windows);
  assert.equal(getVersionBlock(policies, { platform: "ios", appVersion: "1.0.0" }), null);
  assert.equal(getVersionBlock(policies, { platform: "web" }), null);
});

test("legacy Electron identification reads the iSmart version, never the engine version", () => {
  assert.equal(versionFromElectronAgent("Mozilla/5.0 ismart-messenger-electron/1.1.20 Electron/22.3.27"), "1.1.20");
  assert.equal(versionFromElectronAgent("Mozilla/5.0 Electron/22.3.27"), null);
  assert.equal(versionFromElectronAgent("Mozilla/5.0 Chrome/150.0.1"), null);
});

test("admin can enable and roll back a platform policy across login, refresh and existing sessions", async (t) => {
  const policies = new Map();
  const audit = [];
  const Policy = mongoose.model("ClientVersionPolicy");
  const ExactRules = mongoose.model("ExactClientVersionRules");
  const versionRows = new Map();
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
  const admin = { ...staff, _id: new mongoose.Types.ObjectId(), username: "admin", role: "admin",
    refreshSessions: [{ ...staff.refreshSessions[0], appVersion: "1.5.0" }] };
  const users = new Map([staff, delegated, admin].map((user) => [String(user._id), user]));

  t.mock.method(Policy, "find", () => ({ lean: async () => [...policies.values()] }));
  t.mock.method(ExactRules, "find", () => ({ lean: async () => [...versionRows.values()] }));
  t.mock.method(ExactRules, "findById", (id) => ({ lean: async () => versionRows.get(id) }));
  t.mock.method(ExactRules, "updateOne", async ({_id, revision}, update, {upsert}) => {
    const current = versionRows.get(_id);
    if (current ? current.revision !== revision : !upsert) return {modifiedCount: 0};
    versionRows.set(_id, {_id, revision: revision + 1, rules: update.$set.rules});
    return {modifiedCount: 1};
  });
  t.mock.method(User, "aggregate", async () => [{_id: {platform: "ios", version: "1.0.0+4"}}]);
  t.mock.method(UpdateDevice, "aggregate", async () => [{_id: {platform: "desktop_windows", version: "1.0.0"}}]);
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
  t.mock.method(User, "findOne", ({username}) => ({ exec: async () => username === admin.username ? admin : staff }));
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
  const legacyHeader = {
    "user-agent": "Mozilla/5.0 (Windows NT 6.1) ismart-messenger-electron/1.0.0 Electron/22.3.27",
  };
  assert.equal((await request("/protected", admin, "GET", undefined, {
    ...legacyHeader, "x-app-version": "1.5.0",
  })).status, 426);
  assert.equal((await request("/api/auth/login", null, "POST", {
    username: admin.username, password, platform: "windows", deviceUid: "dev-old",
  }, legacyHeader)).status, 426);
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

  const fixtureDir = await fs.mkdtemp(pathTools.join(os.tmpdir(), "ismart-installer-"));
  const filePath = pathTools.join(fixtureDir, "iSmart Setup.exe");
  const fileBytes = Buffer.from("fixture installer bytes");
  await fs.writeFile(filePath, fileBytes);
  t.after(async () => {
    await fs.unlink(filePath);
    await fs.rmdir(fixtureDir);
  });
  const releaseId = String(new mongoose.Types.ObjectId());
  const otherId = String(new mongoose.Types.ObjectId());
  const release = {
    version: "1.5.0",
    platform: "desktop_windows",
    installerKind: "exe",
    fileName: "iSmart Setup.exe",
    filePath,
    checksumSha256: "a".repeat(64),
    isEnabled: true,
  };
  t.mock.method(UpdateRelease, "findById", (id) => ({
    lean: async () => String(id) === releaseId ? release : null,
  }));

  const download = "/api/updates/version-policy/windows/download/" + releaseId;
  assert.equal((await request(download)).status, 404);
  const uploadedPolicy = { enabled: true, minimumVersion: "1.5.0", releaseId };
  assert.equal((await request(path, admin, "PUT", { ...uploadedPolicy, minimumVersion: "2.0.0" })).status, 400);
  assert.equal((await request(path, admin, "PUT", uploadedPolicy)).status, 200);
  const outdated = await (await request("/protected", staff)).json();
  assert.equal(outdated.details.downloadUrl, download);
  assert.ok(outdated.message.includes(base + download));
  assert.equal((await request("/api/updates/version-policy/windows/download/" + otherId)).status, 404);
  assert.equal((await request("/api/updates/releases/" + releaseId + "/download")).ok, false);
  const artifact = await request(download);
  assert.equal(artifact.status, 200);
  assert.match(artifact.headers.get("content-disposition"), /iSmart Setup\.exe/);
  assert.deepEqual(Buffer.from(await artifact.arrayBuffer()), fileBytes);
  release.isEnabled = false;
  assert.equal((await request(download)).status, 404);

  const internalUrl = "http://172.17.100.218:9999/";
  for (const rejected of [
    "http://172.32.100.218:9999/",
    "http://example.test/",
    "http://172.17.100.218:9999@example.test/",
  ]) {
    assert.equal((await request(path, admin, "PUT", { ...policy, downloadUrl: rejected })).status, 400);
  }
  assert.equal((await request(path, admin, "PUT", { ...policy, downloadUrl: internalUrl })).status, 200);
  const privateLinkBlock = await request("/protected", staff);
  assert.equal(privateLinkBlock.status, 426);
  assert.equal((await privateLinkBlock.json()).details.downloadUrl, internalUrl);
  assert.equal((await request(download)).status, 404);

  await request(path, admin, "PUT", { enabled: false });
  const exact = "/api/admin/updates/version-rules";
  const rule = (version, platform = "windows") => `${exact}/${platform}/${version}`;
  const blockVersion = (minimumVersion) => ({ blocked: true, minimumVersion, downloadUrl });
  assert.equal((await request(exact, delegated)).status, 403);
  const listed = await (await request(exact, admin)).json();
  assert.deepEqual(listed.data.observed, [
    {platform: "ios", version: "1.0.0", effectiveBlocked: false},
    {platform: "windows", version: "1.0.0", effectiveBlocked: false},
  ]);
  assert.equal((await request(rule("1.0.0"), admin, "PUT", {})).status, 200);
  assert.equal((await request("/protected", staff)).status, 204);
  assert.equal((await request(rule("1.0.0"), admin, "PUT", blockVersion("1.0.0"))).status, 400);
  assert.equal((await request(rule("1.0.0"), admin, "PUT", blockVersion("1.2.0"))).status, 200);
  assert.equal((await request(rule("1.1.0"), admin, "PUT", blockVersion("1.3.0"))).status, 200);
  assert.equal((await request(rule("1.2.0"), admin, "PUT", blockVersion("1.3.0"))).status, 409);
  const check = (version, platform = "windows") =>
    request(`/api/updates/version-policy/${platform}?version=${encodeURIComponent(version)}`);
  assert.equal((await check("0.9.0")).status, 204);
  assert.equal((await check("1.0.0", "android")).status, 204);
  assert.equal((await check("1.0.0", "ios")).status, 204);
  assert.equal((await check("1.2.0")).status, 204);
  const exactBlock = await check("1.0.0+7");
  assert.equal(exactBlock.status, 426);
  assert.equal((await exactBlock.json()).details.blockedVersion, "1.0.0");
  assert.equal((await request("/protected", staff)).status, 426);
  assert.equal((await request("/protected", admin)).status, 204);
  assert.equal((await request("/api/auth/login", null, "POST", {...login, appVersion: "1.0.0"})).status, 426);
  assert.equal((await request("/api/auth/refresh", null, "POST", {
    refreshToken: buildRefreshToken(staff, "current-nonce", "dev-old"),
  })).status, 426);
  assert.equal((await request(rule("1.0.0"), admin, "PUT", {blocked: false})).status, 200);
  assert.equal((await check("1.0.0")).status, 204);
  assert.equal((await check("1.1.0")).status, 426);
  const finalList = await (await request(exact, admin)).json();
  assert.equal(finalList.data.rules.find((row) => row.version === "1.0.0").minimumVersion, "1.2.0");

  const shared = { enabled: true, minimumVersion: "1.5.0", downloadUrl, floorEnabled: false };
  assert.equal((await request(path, admin, "PUT", shared)).status, 200);
  assert.equal((await request(rule("1.0.0"), admin, "PUT", { blocked: true })).status, 200);
  assert.equal((await request(rule("1.5.0"), admin, "PUT", { blocked: true })).status, 400);
  assert.equal((await check("0.9.0")).status, 204);
  assert.equal((await check("1.0.0")).status, 426);
  assert.equal((await check("1.1.0")).status, 426);
  const sharedNotice = await (await check("1.0.0")).json();
  assert.equal(sharedNotice.details.minimumVersion, "1.5.0");
  assert.equal((await request(path, admin, "PUT", { ...shared, floorEnabled: true, blockUnknown: true })).status, 200);
  assert.equal((await request(rule("1.0.0"), admin, "PUT", { blocked: false })).status, 200);
  assert.equal((await check("1.0.0")).status, 204);
  assert.equal((await check("0.9.0")).status, 426);
  assert.equal((await check("")).status, 426);
  assert.equal((await check("1.1.0")).status, 426);
});
