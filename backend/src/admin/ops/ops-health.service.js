const os = require("node:os");
const fs = require("node:fs/promises");
const path = require("node:path");
const { execFile } = require("node:child_process");
const { promisify } = require("node:util");
const mongoose = require("mongoose");
const { getBackupsRoot, getUploadsRoot } = require("../../utils/storage-paths");
const SystemErrorLog = require("../../chat/models/system-error-log.model");
const logger = require("../../utils/logger");
const { withWorkerLease } = require("./ops-worker-lock");
const { enqueueNotice, deliverPendingNotices } = require("./ops-notice.service");
const { enqueueScheduledGreetings } = require("./ops-greetings.service");

const exec = promisify(execFile);
const dateLabel = new Intl.DateTimeFormat("ar-EG", {
  timeZone: "Africa/Cairo", dateStyle: "medium", timeStyle: "short",
});
const number = new Intl.NumberFormat("ar-EG", { maximumFractionDigits: 1 });
const limits = { memory: 80, cpu: 90, disk: 90, temperature: 85, errors: 5 };
const State = mongoose.model("OpsHealthState", new mongoose.Schema({
  _id: String,
  active: Boolean,
  streak: Number,
  changedAt: Date,
  sampledAt: Date,
  summary: mongoose.Schema.Types.Mixed,
}));

let previousCpu;
let dbOutageAt;
let healthTimer;
let deliveryTimer;
let thermalCache;

function cpuTotals() {
  return os.cpus().reduce((out, cpu) => ({
    idle: out.idle + cpu.times.idle,
    total: out.total + Object.values(cpu.times).reduce((sum, ticks) => sum + ticks, 0),
  }), { idle: 0, total: 0 });
}

function cpuUsage(previous, current) {
  const total = current.total - previous.total;
  const idle = current.idle - previous.idle;
  return total > 0 && idle >= 0 && idle <= total ? 100 * (total - idle) / total : null;
}

async function existingPath(folder) {
  let location = path.resolve(folder);
  for (;;) {
    if (await fs.stat(location).catch(() => null)) return location;
    const parent = path.dirname(location);
    if (parent === location) return null;
    location = parent;
  }
}

async function readDisks() {
  const roots = [
    [getBackupsRoot(), "النسخ الاحتياطي"],
    [getUploadsRoot(), "الملفات المرفوعة"],
    [process.env.OPS_DATA_PATH || process.cwd(), "بيانات الخادم"],
    [os.tmpdir(), "ملفات الخادم المؤقتة"],
  ];
  const volumes = new Map();
  for (const [root, label] of roots) {
    try {
      const location = await existingPath(root);
      if (!location) continue;
      const stats = await fs.statfs(location);
      if (!(stats.blocks > 0) || !(stats.bsize > 0)) continue;
      const fileStats = await fs.stat(location);
      const volume = process.platform === "win32"
        ? path.parse(location).root.toLowerCase()
        : String(fileStats.dev);
      const type = volumes.get(volume) || {
        freeBytes: stats.bavail * stats.bsize,
        usedPercent: 100 * (stats.blocks - stats.bavail) / stats.blocks,
        labels: [],
      };
      type.labels.push(label);
      volumes.set(volume, type);
    } catch (_) {
      // The filesystem may not expose capacity, or a mount can disappear.
    }
  }
  return [...volumes].map(([key, sample]) => ({ key, ...sample }));
}

function validTemperature(value) {
  return Number.isFinite(value) && value >= 5 && value <= 150;
}

async function readLinuxTemperature() {
  const root = "/sys/class/thermal";
  const entries = await fs.readdir(root).catch(() => []);
  const values = await Promise.all(entries.filter((name) => /^thermal_zone\d+$/.test(name)).map(async (name) => {
    const zone = path.join(root, name);
    try {
      const type = await fs.readFile(path.join(zone, "type"), "utf8");
      if (!/cpu|x86_pkg_temp|soc_thermal/i.test(type)) return null;
      return Number(await fs.readFile(path.join(zone, "temp"), "utf8")) / 1000;
    } catch (_) {
      return null;
    }
  }));
  const hwmonRoot = "/sys/class/hwmon";
  const monitors = await fs.readdir(hwmonRoot).catch(() => []);
  for (const name of monitors.filter((name) => /^hwmon\d+$/.test(name))) {
    const folder = path.join(hwmonRoot, name);
    const driver = await fs.readFile(path.join(folder, "name"), "utf8").catch(() => "");
    if (!/^(coretemp|k10temp|zenpower|cpu_thermal)/i.test(driver)) continue;
    const files = await fs.readdir(folder).catch(() => []);
    for (const file of files.filter((entry) => /^temp\d+_input$/.test(entry))) {
      const raw = await fs.readFile(path.join(folder, file), "utf8").catch(() => "");
      if (raw.trim()) values.push(Number(raw) / 1000);
    }
  }
  return values.filter(validTemperature);
}

async function readTemperature(now) {
  if (process.platform === "linux") {
    const values = await readLinuxTemperature();
    return values.length ? { celsius: Math.max(...values), cpuSensor: true } : null;
  }
  if (process.platform !== "win32") return null;
  if (thermalCache && now.getTime() - thermalCache.at < 5 * 60_000) return thermalCache.value;
  const result = await exec("powershell.exe", [
    "-NoProfile", "-NonInteractive", "-Command",
    "Get-CimInstance -Namespace root/WMI -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop | Select-Object -ExpandProperty CurrentTemperature",
  ], { timeout: 3000, windowsHide: true }).catch(() => ({ stdout: "" }));
  const values = result.stdout.split(/\s+/).filter(Boolean).map((value) => Number(value) / 10 - 273.15)
    .filter(validTemperature);
  const value = values.length ? { celsius: Math.max(...values), cpuSensor: false } : null;
  thermalCache = { at: now.getTime(), value };
  return value;
}

function metricSignals(sample) {
  const percentage = (value) => number.format(value) + "٪";
  const signals = [
    { key: "memory", title: "استهلاك ذاكرة الخادم", value: sample.memory, threshold: limits.memory, reset: 75, format: percentage },
    { key: "cpu", title: "استهلاك المعالج", value: sample.cpu, threshold: limits.cpu, reset: 80, format: percentage },
    { key: "temperature", title: sample.temperature?.cpuSensor ? "حرارة المعالج" : "حرارة مستشعر الخادم",
      value: sample.temperature?.celsius, threshold: limits.temperature, reset: 78,
      format: (value) => number.format(value) + " درجة مئوية" },
    { key: "server-errors", title: "أخطاء الخادم خلال آخر خمس دقائق", value: sample.errors,
      threshold: limits.errors, reset: 1, format: (value) => number.format(value) + " طلبات فاشلة" },
  ];
  for (const disk of sample.disks) {
    signals.push({
      key: "disk:" + disk.key, title: "مساحة قرص " + disk.labels.join(" و"),
      value: disk.usedPercent, threshold: limits.disk, reset: 85,
      format: (value) => percentage(value) + " مستخدمة، والمتاح " + number.format(disk.freeBytes / 1024 ** 3) + " جيجابايت",
    });
  }
  return signals;
}

async function persistSignal(signal, now) {
  if (signal.value == null || !Number.isFinite(signal.value)) return;
  const state = await State.findById(signal.key).lean();
  const lastActive = state?.active === true;
  const mayChange = lastActive ? signal.value <= signal.reset : signal.value >= signal.threshold;
  const streak = mayChange ? (state?.streak || 0) + 1 : 0;
  const changed = streak >= 2;
  const summary = { title: signal.title, reading: signal.format(signal.value) };
  if (changed) {
    const subject = lastActive ? "تحسّنت الحالة" : "تنبيه من مراقبة الخادم";
    const threshold = lastActive ? signal.reset : signal.threshold;
    await enqueueNotice("health", "health:" + signal.key + ":" + (state?.sampledAt?.toISOString() || now.toISOString()),
      subject + "\n" + summary.title + ": " + summary.reading +
      "\nالحد المرجعي: " + number.format(threshold) +
      "\nوقت القياس: " + dateLabel.format(now) + " بتوقيت القاهرة.");
  }
  await State.updateOne({ _id: signal.key }, { $set: {
    active: changed ? !lastActive : lastActive, streak: changed ? 0 : streak,
    sampledAt: now, summary, ...(changed ? { changedAt: now } : {}),
  } }, { upsert: true });
}

async function sampleHealth(now = new Date()) {
  if (mongoose.connection.readyState !== 1) {
    dbOutageAt ||= now;
    previousCpu = undefined;
    return;
  }

  const totals = cpuTotals();
  const cpu = previousCpu ? cpuUsage(previousCpu, totals) : null;
  previousCpu = totals;
  return withWorkerLease("health", async () => {
    if (dbOutageAt) {
      const start = dbOutageAt;
      const bucket = Math.floor(now.getTime() / 300_000);
      await enqueueNotice("health", "health:database-recovered:" + bucket,
        "عاد الاتصال بقاعدة البيانات.\nتعذّر الاتصال منذ " + dateLabel.format(start) +
        " وعاد الساعة " + dateLabel.format(now) + " بتوقيت القاهرة.");
      if (dbOutageAt === start) dbOutageAt = undefined;
    }
    const recent = await State.exists({
      _id: "summary", sampledAt: { $gte: new Date(now.getTime() - 45_000) },
    });
    if (recent) return;
    const [disks, temperature, errors] = await Promise.all([
      readDisks(), readTemperature(now),
      SystemErrorLog.countDocuments({
        statusCode: { $gte: 500 },
        createdAt: { $gte: new Date(now.getTime() - 5 * 60_000) },
      }),
    ]);
    const totalMemory = os.totalmem();
    const sample = { cpu, memory: totalMemory > 0 ? 100 * (totalMemory - os.freemem()) / totalMemory : null,
      disks, temperature, errors };
    for (const signal of metricSignals(sample)) await persistSignal(signal, now);
    await State.updateOne({ _id: "summary" }, { $set: {
      sampledAt: now, summary: sample,
    } }, { upsert: true });
  });
}

async function healthStatus() {
  const [sample, alerts] = await Promise.all([
    State.findById("summary").lean(),
    State.find({ active: true }).select("summary changedAt sampledAt").sort({ changedAt: -1 }).lean(),
  ]);
  return { metrics: sample?.summary || null, sampledAt: sample?.sampledAt || null, alerts, limits };
}

function startOpsMonitoring(io) {
  if (deliveryTimer) return;
  let measuring = false;
  let delivering = false;
  let schedulingGreetings = false;
  let checkedGreetingMinute;
  async function scheduleGreetings() {
    if (schedulingGreetings || mongoose.connection.readyState !== 1) return;
    const now = new Date();
    const minute = Math.floor(now.getTime() / 60_000);
    if (checkedGreetingMinute === minute) return;
    schedulingGreetings = true;
    try {
      await enqueueScheduledGreetings(now);
      checkedGreetingMinute = minute;
    } catch (error) {
      logger.warn("ops.greeting_scheduler_failed", { message: error.message });
    } finally {
      schedulingGreetings = false;
    }
  }
  async function measure() {
    if (measuring) return;
    measuring = true;
    try { await sampleHealth(); }
    catch (error) { logger.warn("ops.health_sample_failed", { message: error.message }); }
    finally { measuring = false; }
  }
  async function deliver() {
    if (delivering || mongoose.connection.readyState !== 1) return;
    delivering = true;
    try { await deliverPendingNotices(io); }
    catch (error) { logger.warn("ops.notice_worker_failed", { message: error.message }); }
    finally { delivering = false; }
  }
  healthTimer = setInterval(measure, 60_000);
  const tick = () => {
    void scheduleGreetings();
    void deliver();
  };
  deliveryTimer = setInterval(tick, 15_000);
  healthTimer.unref();
  deliveryTimer.unref();
  void measure();
  tick();
}

function stopOpsMonitoring() {
  clearInterval(healthTimer);
  clearInterval(deliveryTimer);
  deliveryTimer = null;
}

module.exports = { cpuUsage, metricSignals, persistSignal, sampleHealth, healthStatus, startOpsMonitoring, stopOpsMonitoring };
