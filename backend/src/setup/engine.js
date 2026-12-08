"use strict";

/**
 * Install / reconfigure / uninstall orchestration.
 *
 * The engine is UI-agnostic: it reports progress through an `emit` callback
 * ({ type: "step" | "log" | "done" | "error", ... }) consumed by the web
 * wizard (Server-Sent Events) and by the headless CLI alike.
 */

const fs = require("fs");
const path = require("path");
const {
  IS_WIN,
  IS_LINUX,
  isElevated,
  isPortFree,
  isPortOpen,
  waitFor,
  httpJson,
  generateSecret,
  localIPv4Addresses,
  freeDiskBytes,
  runPowerShell,
  runCommand,
} = require("./exec");
const paths = require("./paths");
const deps = require("./deps");
const service = require("./service");

const STEPS = [
  { id: "preflight", label: "فحص النظام" },
  { id: "files", label: "نسخ ملفات البرنامج" },
  { id: "mongo", label: "قاعدة البيانات MongoDB" },
  { id: "redis", label: "Redis (اختياري)" },
  { id: "config", label: "كتابة الإعدادات وحساب الأدمن" },
  { id: "firewall", label: "فتح البورت في الجدار الناري" },
  { id: "service", label: "تسجيل وتشغيل الخدمة" },
  { id: "verify", label: "التحقق من التشغيل وتسجيل دخول الأدمن" },
];

const USERNAME_RE = /^[a-z0-9._-]{3,50}$/;

function normalizeOptions(raw = {}) {
  const d = paths.defaults();
  const port = Number(raw.port || 5000);
  const ip = String(raw.publicHost || localIPv4Addresses()[0] || "127.0.0.1").trim();
  const options = {
    port,
    publicHost: ip,
    installDir: String(raw.installDir || d.installDir).trim(),
    dataDir: String(raw.dataDir || d.dataDir).trim(),
    configPath: String(raw.configPath || d.configPath).trim(),
    mongoMode: raw.mongoMode === "external" ? "external" : "local",
    mongoUri: String(raw.mongoUri || "mongodb://127.0.0.1:27017/ismart_messenger").trim(),
    redis: raw.redis === true || raw.redis === "true",
    openFirewall: raw.openFirewall !== false && raw.openFirewall !== "false",
    adminUsername: String(raw.adminUsername || "").trim().toLowerCase(),
    adminPassword: String(raw.adminPassword || ""),
    adminFullName: String(raw.adminFullName || "System Administrator").trim().slice(0, 120),
    corsExtra: String(raw.corsExtra || "").trim(),
    maxFileSizeMb: Number(raw.maxFileSizeMb) || null,
  };
  return options;
}

function validateOptions(options, { requireAdmin }) {
  const errors = [];
  if (!Number.isInteger(options.port) || options.port < 1 || options.port > 65535) {
    errors.push("رقم البورت غير صحيح");
  }
  for (const key of ["installDir", "dataDir", "configPath"]) {
    if (!path.isAbsolute(options[key])) errors.push(`المسار ${key} لازم يكون مسار كامل`);
  }
  if (!/^mongodb(\+srv)?:\/\//.test(options.mongoUri)) errors.push("رابط MongoDB غير صحيح");
  if (requireAdmin || options.adminUsername || options.adminPassword) {
    if (!USERNAME_RE.test(options.adminUsername)) {
      errors.push("اسم مستخدم الأدمن: 3-50 حرف إنجليزي صغير/أرقام/. _ -");
    }
    if (options.adminPassword.length < 8) errors.push("كلمة مرور الأدمن لازم 8 أحرف على الأقل");
  }
  return errors;
}

function buildConfig(options, previous) {
  const baseUrl = `http://${options.publicHost}:${options.port}`;
  const cors = new Set([
    baseUrl,
    `http://localhost:${options.port}`,
    `http://127.0.0.1:${options.port}`,
    // Electron desktop app serves the Flutter web build from this local port.
    "http://127.0.0.1:27862",
    "http://localhost:27862",
    ...options.corsExtra.split(",").map((s) => s.trim()).filter(Boolean),
  ]);
  const config = {
    ...(previous || {}),
    NODE_ENV: "production",
    HOST: "0.0.0.0",
    PORT: options.port,
    BASE_URL: baseUrl,
    MONGODB_URI: options.mongoUri,
    // Keep the existing secret on reinstall so users stay signed in.
    JWT_SECRET: previous?.JWT_SECRET || generateSecret(48),
    CORS_ORIGIN: [...cors].join(","),
    TRUST_PROXY: previous?.TRUST_PROXY ?? 1,
    UPLOADS_DIR: path.join(options.dataDir, "uploads"),
    BACKUPS_DIR: path.join(options.dataDir, "backups"),
    UPDATE_RELEASES_DIR: path.join(options.dataDir, "releases"),
    MAX_FILE_SIZE_MB: options.maxFileSizeMb || previous?.MAX_FILE_SIZE_MB || 200,
    ADMIN_WEB_DIR: path.join(options.installDir, "admin-web"),
    ISMART_INSTALL_DIR: options.installDir,
  };
  if (options.redis) config.REDIS_URL = "redis://127.0.0.1:6379";
  else delete config.REDIS_URL;

  if (options.adminUsername && options.adminPassword) {
    // Consumed once by bootstrap-admin.service, which then wipes the password from this file.
    Object.assign(config, {
      BOOTSTRAP_ADMIN_ENABLED: "true",
      BOOTSTRAP_ADMIN_FORCE: "true",
      BOOTSTRAP_ADMIN_USERNAME: options.adminUsername,
      BOOTSTRAP_ADMIN_PASSWORD: options.adminPassword,
      BOOTSTRAP_ADMIN_FULL_NAME: options.adminFullName,
    });
  }
  return config;
}

function copyDir(src, dest) {
  fs.mkdirSync(dest, { recursive: true });
  for (const entry of fs.readdirSync(src, { withFileTypes: true })) {
    const from = path.join(src, entry.name);
    const to = path.join(dest, entry.name);
    if (entry.isDirectory()) copyDir(from, to);
    else fs.copyFileSync(from, to);
  }
}

async function preflight(options, emitLog) {
  if (!IS_WIN && !IS_LINUX) throw new Error("التثبيت مدعوم على Windows و Linux فقط");
  if (!isElevated()) {
    throw new Error(IS_WIN ? "شغّل البرنامج كـ Administrator" : "شغّل البرنامج بصلاحيات root (sudo)");
  }
  const status = await service.serviceStatus();
  if (status !== "running" && !(await isPortFree(options.port))) {
    throw new Error(`البورت ${options.port} مستخدم من برنامج تاني. اختار بورت مختلف.`);
  }
  const free = freeDiskBytes(options.dataDir);
  if (free !== null) {
    emitLog(`Free disk space: ${(free / 1073741824).toFixed(1)} GB`);
    if (free < 2 * 1073741824) throw new Error("المساحة الفاضية أقل من 2GB");
  }
  if (options.mongoMode === "local" && !deps.cpuSupportsAvx()) {
    const { port } = deps.parseMongoHostPort(options.mongoUri);
    if (!(await isPortOpen("127.0.0.1", port))) {
      throw new Error(
        "المعالج لا يدعم AVX المطلوب لـ MongoDB. في Proxmox غيّر CPU type إلى host، أو استخدم MongoDB خارجي.",
      );
    }
  }
  emitLog(`Platform: ${process.platform} ${process.arch}`);
}

async function installFiles(options, emitLog) {
  const { exeName } = paths.defaults();
  fs.mkdirSync(options.installDir, { recursive: true });
  for (const sub of ["uploads", "backups", "releases", "logs"]) {
    fs.mkdirSync(path.join(options.dataDir, sub), { recursive: true });
  }
  const targetExe = path.join(options.installDir, exeName);
  if (!process.pkg) {
    emitLog("Development mode: skipping binary copy (not a packaged build).");
    return process.execPath;
  }
  if (path.resolve(process.execPath).toLowerCase() !== path.resolve(targetExe).toLowerCase()) {
    if ((await service.serviceStatus()) === "running") {
      emitLog("Stopping the running service to replace its files...");
      await service.controlService("stop", options.installDir).catch(() => {});
      await waitFor(async () => (await service.serviceStatus()) !== "running", { timeoutMs: 30000 });
    }
    fs.copyFileSync(process.execPath, targetExe);
    emitLog(`Installed ${targetExe}`);
  }
  const adminWeb = paths.findAdminWebDir();
  const targetWeb = path.join(options.installDir, "admin-web");
  if (adminWeb && path.resolve(adminWeb) !== path.resolve(targetWeb)) {
    fs.rmSync(targetWeb, { recursive: true, force: true });
    copyDir(adminWeb, targetWeb);
    emitLog("Admin panel (web) installed.");
  } else if (!adminWeb) {
    emitLog("Warning: admin-web folder not found next to the installer; /admin will be unavailable.");
  }
  return targetExe;
}

async function verifyRunning(options, emitLog) {
  const base = `http://127.0.0.1:${options.port}`;
  emitLog(`Waiting for ${base}/health ...`);
  const healthy = await waitFor(async () => {
    const res = await httpJson("GET", `${base}/health`);
    return res.status === 200 && res.json?.loginReady === true;
  }, { timeoutMs: 120000, intervalMs: 2000 });
  if (!healthy) {
    const logs = await service.readServiceLogs(options.dataDir, 40);
    throw new Error(`الخدمة لم تستجب خلال دقيقتين.\n${logs}`);
  }
  emitLog("API is healthy.");
  if (options.adminUsername && options.adminPassword) {
    const login = await httpJson("POST", `${base}/api/auth/login`, {
      username: options.adminUsername,
      password: options.adminPassword,
    });
    if (login.status !== 200) {
      throw new Error(`فشل تسجيل دخول الأدمن (HTTP ${login.status}): ${login.json?.message || login.text}`);
    }
    emitLog(`Admin "${options.adminUsername}" can sign in.`);
  }
}

// ProgramData is readable by every local user by default, and the config holds
// the JWT secret and the database URI. Keep it to SYSTEM (the service account)
// and Administrators. SIDs are used because group names are localized.
async function lockDownConfigDir(configDir, log) {
  if (!IS_WIN) return;
  const result = await runCommand("icacls", [
    configDir,
    "/inheritance:r",
    "/grant:r", "*S-1-5-18:(OI)(CI)F",
    "/grant:r", "*S-1-5-32-544:(OI)(CI)F",
    "/C", "/Q",
  ]);
  // Children inherit the new ACL; no /T so a reinstall over a large uploads tree stays fast.
  if (result.code !== 0) log(`Warning: could not restrict access to ${configDir}: ${result.stderr || result.stdout}`);
}

async function createWindowsShortcuts(options) {
  if (!IS_WIN) return;
  const publicDesktop = path.join(process.env.PUBLIC || "C:\\Users\\Public", "Desktop");
  const startMenu = path.join(
    process.env.ProgramData || "C:\\ProgramData",
    "Microsoft", "Windows", "Start Menu", "Programs", "iSmart Server",
  );
  const exe = path.join(options.installDir, paths.defaults().exeName);
  for (const dir of [publicDesktop, startMenu]) {
    try {
      fs.mkdirSync(dir, { recursive: true });
      fs.writeFileSync(
        path.join(dir, "iSmart Admin Panel.url"),
        `[InternetShortcut]\r\nURL=http://localhost:${options.port}/admin/\r\n`,
      );
    } catch (_) {}
  }
  const script = [
    "$s = New-Object -ComObject WScript.Shell",
    `$l = $s.CreateShortcut('${path.join(startMenu, "iSmart Server Console.lnk").replace(/'/g, "''")}')`,
    `$l.TargetPath = '${exe.replace(/'/g, "''")}'`,
    "$l.Arguments = '--setup'",
    "$l.Save()",
  ].join("; ");
  await runPowerShell(script).catch(() => {});
}

/**
 * Full install (also used to reconfigure an existing install: data, secrets
 * and the database are preserved).
 */
async function install(rawOptions, emit) {
  const options = normalizeOptions(rawOptions);
  const existingConfigPath = paths.findExistingConfigPath();
  const previous = existingConfigPath ? paths.readConfig(existingConfigPath) : null;
  const errors = validateOptions(options, { requireAdmin: !previous });
  if (errors.length) throw new Error(errors.join("\n"));

  const log = (message) => emit({ type: "log", message: String(message) });
  const run = async (id, fn) => {
    emit({ type: "step", id, state: "running" });
    try {
      const result = await fn();
      emit({ type: "step", id, state: result === "skipped" ? "skipped" : "done" });
    } catch (error) {
      emit({ type: "step", id, state: "failed", message: error.message });
      throw error;
    }
  };

  let exePath;
  await run("preflight", () => preflight(options, log));
  await run("files", async () => { exePath = await installFiles(options, log); });
  await run("mongo", async () => {
    if (options.mongoMode === "local") {
      await deps.ensureLocalMongo(options.mongoUri, log);
    } else {
      const test = await deps.testMongoUri(options.mongoUri, 10000);
      if (!test.ok) throw new Error(`تعذّر الاتصال بـ MongoDB: ${test.error}`);
      log(`Connected to external MongoDB ${test.version || ""}`);
    }
  });
  await run("redis", async () => {
    if (!options.redis) return "skipped";
    await deps.ensureLocalRedis(log);
  });
  await run("config", async () => {
    paths.writeConfig(options.configPath, buildConfig(options, previous));
    await lockDownConfigDir(path.dirname(options.configPath), log);
    log(`Config written to ${options.configPath}`);
  });
  await run("firewall", async () => {
    if (!options.openFirewall) return "skipped";
    await deps.openFirewallPort(options.port, log);
  });
  await run("service", () =>
    service.installService(
      {
        installDir: options.installDir,
        exePath,
        configPath: options.configPath,
        dataDir: options.dataDir,
        dependsOnMongo: IS_WIN && options.mongoMode === "local",
      },
      log,
    ),
  );
  await run("verify", () => verifyRunning(options, log));
  await createWindowsShortcuts(options);

  const urls = [options.publicHost, ...localIPv4Addresses()]
    .filter((v, i, a) => a.indexOf(v) === i)
    .map((host) => `http://${host}:${options.port}`);
  emit({ type: "done", serverUrls: urls, adminUrl: `${urls[0]}/admin/` });
}

async function uninstall({ removeData = false } = {}, emit = () => {}) {
  const configPath = paths.findExistingConfigPath();
  const config = configPath ? paths.readConfig(configPath) : null;
  const d = paths.defaults();
  const installDir = config?.ISMART_INSTALL_DIR || d.installDir;
  emit({ type: "log", message: "Stopping and removing the service..." });
  await service.uninstallService(installDir);
  if (config?.PORT) await deps.closeFirewallPort(config.PORT).catch(() => {});
  if (removeData) {
    const dataDir = config?.UPLOADS_DIR ? path.dirname(config.UPLOADS_DIR) : d.dataDir;
    fs.rmSync(dataDir, { recursive: true, force: true });
    if (configPath) fs.rmSync(configPath, { force: true });
    emit({ type: "log", message: "Data removed (the MongoDB database itself was not dropped)." });
  }
  emit({ type: "done" });
}

/** Snapshot used by the management console and `--doctor`. */
async function status() {
  const configPath = paths.findExistingConfigPath();
  const config = configPath ? paths.readConfig(configPath) : null;
  const port = Number(config?.PORT || 5000);
  const serviceState = await service.serviceStatus();
  let health = null;
  try {
    const res = await httpJson("GET", `http://127.0.0.1:${port}/health`, undefined, 4000);
    health = res.json;
  } catch (_) {}
  const mongo = config?.MONGODB_URI ? deps.parseMongoHostPort(config.MONGODB_URI) : null;
  return {
    installed: Boolean(config),
    configPath,
    config: paths.sanitizeConfig(config),
    service: serviceState,
    health,
    mongoReachable: mongo ? await isPortOpen(mongo.host, mongo.port) : null,
    redisReachable: config?.REDIS_URL ? await isPortOpen("127.0.0.1", 6379) : null,
    adminWebInstalled: Boolean(paths.findAdminWebDir(config?.ADMIN_WEB_DIR ? [config.ADMIN_WEB_DIR] : [])),
  };
}

module.exports = {
  STEPS,
  normalizeOptions,
  validateOptions,
  buildConfig,
  install,
  uninstall,
  status,
};
