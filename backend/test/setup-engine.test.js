"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const http = require("node:http");

const engine = require("../src/setup/engine");
const paths = require("../src/setup/paths");
const deps = require("../src/setup/deps");

test("setup: normalizeOptions applies safe defaults", () => {
  const options = engine.normalizeOptions({});
  assert.equal(options.port, 5000);
  assert.equal(options.mongoMode, "local");
  assert.match(options.mongoUri, /^mongodb:\/\/127\.0\.0\.1:27017\//);
  assert.equal(options.openFirewall, true);
  assert.equal(options.redis, false);
});

test("setup: validateOptions requires a strong admin on fresh install", () => {
  const options = engine.normalizeOptions({ adminUsername: "Admin!", adminPassword: "123" });
  const errors = engine.validateOptions(options, { requireAdmin: true });
  assert.equal(errors.length, 2);
  const good = engine.normalizeOptions({ adminUsername: "it.admin", adminPassword: "longpassword" });
  assert.deepEqual(engine.validateOptions(good, { requireAdmin: true }), []);
});

test("setup: admin is optional when reconfiguring", () => {
  const options = engine.normalizeOptions({});
  assert.deepEqual(engine.validateOptions(options, { requireAdmin: false }), []);
});

test("setup: buildConfig keeps the JWT secret on reinstall and sets CORS for desktop", () => {
  const options = engine.normalizeOptions({
    publicHost: "10.0.0.5",
    port: 5000,
    adminUsername: "admin",
    adminPassword: "longpassword",
  });
  const fresh = engine.buildConfig(options, null);
  assert.ok(fresh.JWT_SECRET.length >= 40);
  assert.equal(fresh.NODE_ENV, "production");
  assert.equal(fresh.BASE_URL, "http://10.0.0.5:5000");
  assert.match(fresh.CORS_ORIGIN, /http:\/\/127\.0\.0\.1:27862/);
  assert.match(fresh.CORS_ORIGIN, /http:\/\/10\.0\.0\.5:5000/);
  assert.equal(fresh.BOOTSTRAP_ADMIN_USERNAME, "admin");
  assert.equal(fresh.REDIS_URL, undefined);

  const again = engine.buildConfig(engine.normalizeOptions({ redis: true }), { JWT_SECRET: "keep-me", MAX_FILE_SIZE_MB: 50 });
  assert.equal(again.JWT_SECRET, "keep-me");
  assert.equal(again.MAX_FILE_SIZE_MB, 50);
  assert.equal(again.REDIS_URL, "redis://127.0.0.1:6379");
  assert.equal(again.BOOTSTRAP_ADMIN_PASSWORD, undefined);
});

test("setup: sanitizeConfig hides secrets and Mongo credentials", () => {
  const safe = paths.sanitizeConfig({
    JWT_SECRET: "x",
    BOOTSTRAP_ADMIN_PASSWORD: "y",
    RESTORE_EMERGENCY_TOKEN: "z",
    MONGODB_URI: "mongodb://user:pass@db:27017/app",
    PORT: 5000,
  });
  assert.deepEqual(Object.keys(safe).sort(), ["MONGODB_URI", "PORT"]);
  assert.equal(safe.MONGODB_URI, "mongodb://***@db:27017/app");
});

test("setup: parseMongoHostPort handles credentials and defaults", () => {
  assert.deepEqual(deps.parseMongoHostPort("mongodb://u:p@10.1.1.1:27018/db"), { host: "10.1.1.1", port: 27018 });
  assert.deepEqual(deps.parseMongoHostPort("mongodb://localhost/db"), { host: "localhost", port: 27017 });
});

test("setup: console rejects requests without the access token", async () => {
  process.env.ISMART_SETUP_PORT = "18190";
  const { startSetupServer } = require("../src/setup/setup-server");
  const originalWrite = process.stdout.write.bind(process.stdout);
  process.stdout.write = () => true;
  let handle;
  try {
    handle = await startSetupServer({ open: false });
  } finally {
    process.stdout.write = originalWrite;
  }
  const get = (urlPath, headers = {}) =>
    new Promise((resolve, reject) => {
      http.get({ host: "127.0.0.1", port: handle.port, path: urlPath, headers }, (res) => {
        res.resume();
        resolve(res);
      }).on("error", reject);
    });
  try {
    assert.equal((await get("/api/state")).statusCode, 401);
    assert.equal((await get("/api/state?token=wrong")).statusCode, 401);
    const login = await get(`/?token=${handle.token}`);
    assert.equal(login.statusCode, 302);
    assert.match(String(login.headers["set-cookie"]), /HttpOnly/);
    assert.equal((await get("/api/state", { Cookie: `ismart_setup=${handle.token}` })).statusCode, 200);
  } finally {
    handle.server.close();
  }
});

test("picks a MongoDB build that supports the Windows version", () => {
  const { mongoWindowsMsiUrl } = require("../src/setup/deps");
  assert.match(mongoWindowsMsiUrl("10.0.14393"), /6\.0\.\d+-signed\.msi$/); // Server 2016
  assert.match(mongoWindowsMsiUrl("10.0.17763"), /7\.0\.\d+-signed\.msi$/); // Server 2019
  assert.match(mongoWindowsMsiUrl("10.0.26100"), /7\.0\.\d+-signed\.msi$/); // Server 2025
});
