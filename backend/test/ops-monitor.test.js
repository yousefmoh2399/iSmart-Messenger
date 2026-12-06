const test = require("node:test");
const assert = require("node:assert/strict");

process.env.REDIS_URL = "";

const { nextBusinessBackup } = require("../src/admin/backup/backup-jobs.service");
const { cpuUsage, metricSignals } = require("../src/admin/ops/ops-health.service");

test("requested backup uses Cairo's 5 PM cutoff in winter, summer and at the boundary", () => {
  const next = (utc) => nextBusinessBackup(new Date(utc)).toISOString();
  assert.equal(next("2026-12-06T14:59:59Z"), "2026-12-06T15:00:00.000Z");
  assert.equal(next("2026-12-06T15:00:00Z"), "2026-12-07T15:00:00.000Z");
  assert.equal(next("2026-07-06T04:30:00Z"), "2026-07-06T14:00:00.000Z");
  assert.equal(next("2026-12-31T23:00:00Z"), "2027-01-01T15:00:00.000Z");
});

test("CPU usage uses elapsed ticks and rejects an unavailable sample", () => {
  assert.equal(cpuUsage({ total: 100, idle: 60 }, { total: 200, idle: 70 }), 90);
  assert.equal(cpuUsage({ total: 100, idle: 60 }, { total: 100, idle: 60 }), null);
  assert.equal(cpuUsage({ total: 100, idle: 60 }, { total: 110, idle: 80 }), null);
});

test("health signals carry real readings, thresholds and Arabic descriptions", () => {
  const signals = metricSignals({
    memory: 82, cpu: 92, temperature: null, errors: 5,
    disks: [{ key: "local", usedPercent: 95, freeBytes: 512 * 1024 ** 2, labels: ["النسخ الاحتياطي"] }],
  });
  const byKey = new Map(signals.map((signal) => [signal.key, signal]));
  assert.equal(byKey.get("memory").threshold, 80);
  assert.equal(byKey.get("memory").reset, 75);
  assert.equal(byKey.get("cpu").value, 92);
  assert.equal(byKey.get("server-errors").threshold, 5);
  assert.ok(byKey.get("temperature").value == null);
  assert.match(byKey.get("disk:local").format(95), /المتاح/);
  assert.equal(byKey.get("disk:local").threshold, 90);
});
