// Expand libuv threadpool before any crypto/fs/bcrypt work runs so morning bcrypt logins
// do not starve file/avatar disk reads and HTTP serving.
if (!process.env.UV_THREADPOOL_SIZE) {
  process.env.UV_THREADPOOL_SIZE = "16";
}

const { TextEncoder, TextDecoder } = require("text-encoding");
const util = require("util");
global.TextEncoder = TextEncoder;
global.TextDecoder = TextDecoder;
util.TextEncoder = TextEncoder;
util.TextDecoder = TextDecoder;

// ─── CLI argument handling ────────────────────────────────────────────────────
// Supported flags:
//   (no flags, packaged exe)  Opens the setup / management console in the browser
//   --setup | --install       Setup & management console (web UI)
//   --setup --unattended --answers <file.json>   Headless install (scripts / CI)
//   --uninstall [--remove-data]                  Remove the service
//   --doctor                  Print a health report
//   --backup                  Create a backup now (uses the installed config)
//   --config <path>           Run the API server with this JSON config (used by the service)

const args = process.argv.slice(2);
const fs = require("fs");

// --config: load a JSON config file into process.env BEFORE env.js runs
const configArgIdx = args.indexOf("--config");
if (configArgIdx !== -1 && args[configArgIdx + 1]) {
  const configPath = args[configArgIdx + 1];
  if (!process.env.ISMART_CONFIG_PATH) process.env.ISMART_CONFIG_PATH = configPath;
  try {
    if (fs.existsSync(configPath)) {
      const fileConfig = JSON.parse(fs.readFileSync(configPath, "utf8"));
      for (const [key, value] of Object.entries(fileConfig)) {
        if (process.env[key] === undefined) {
          process.env[key] = String(value);
        }
      }
    }
  } catch (e) {
    // eslint-disable-next-line no-console
    console.error(`[server] Failed to load --config file: ${e.message}`);
  }
}

// ─── Server ───────────────────────────────────────────────────────────────────
// Server dependencies are required lazily so the setup console starts fast and
// never trips production-only config checks before a config exists.

let serverRef = null;

async function startServer() {
  const http     = require("http");
  const app      = require("./app");
  const { connectDatabase }            = require("./config/database");
  const { host, port }                 = require("./config/env");
  const { ensureDefaultRoles }         = require("./chat/services/role.service");
  const { ensureDirectoryIndexes }     = require("./chat/services/directory-index.service");
  const { initializeChatSocketServer } = require("./chat/sockets/chat.socket");
  const logger                         = require("./utils/logger");
  const { ensureBootstrapAdmins }      = require("./services/bootstrap-admin.service");
  const { sanitizeBroadcastConversations } = require("./chat/services/chat.service");
  const { startPrinterScheduler }      = require("./printers/services/printer-scheduler.service");

  await connectDatabase();
  await ensureDefaultRoles();
  await ensureDirectoryIndexes();
  await ensureBootstrapAdmins();
  await sanitizeBroadcastConversations();

  const server = http.createServer(app);
  serverRef = server;

  // Allow large file uploads/downloads over slow branch VPNs to complete without being closed.
  // Set keepAliveTimeout and requestTimeout generously so slow uploads never hang up.
  server.keepAliveTimeout = 300_000; // 5 minutes
  server.headersTimeout   = 305_000; // must be > keepAliveTimeout
  server.requestTimeout   = 1800_000; // 30 minutes for slow network uploads
  server.timeout          = 1800_000;

  const io = initializeChatSocketServer(server);
  app.set("io", io);
  require("./admin/ops/ops-health.service").startOpsMonitoring(io);
  startPrinterScheduler();

  const { startMessageScheduler } = require("./services/scheduler.service");
  startMessageScheduler(io);

  const { startBackupScheduler, stopBackupScheduler } = require("./admin/backup/backup-scheduler.service");
  startBackupScheduler(io);

  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, host, () => {
      server.off("error", reject);
      logger.info("server.listening", { host, port });
      resolve();
    });
  });
}

async function shutdown(signal) {
  const logger = require("./utils/logger");
  const mongoose = require("mongoose");
  logger.info("server.shutdown.start", { signal });
  try { require("./admin/ops/ops-health.service").stopOpsMonitoring(); } catch (_) {}
  try { require("./printers/services/printer-scheduler.service").stopPrinterScheduler(); } catch (_) {}
  try { require("./admin/backup/backup-scheduler.service").stopBackupScheduler(); } catch (_) {}
  try {
    if (serverRef) {
      await new Promise((resolve) => serverRef.close(() => resolve()));
    }
  } catch (_) {}
  try { await require("./config/redis").closeRedisClient(); } catch (_) {}
  try { await mongoose.connection.close(false); } catch (_) {}
  logger.info("server.shutdown.done", { signal });
  process.exit(0);
}

function attachServerProcessHandlers() {
  const logger = require("./utils/logger");
  process.on("SIGINT",  () => shutdown("SIGINT"));
  process.on("SIGTERM", () => shutdown("SIGTERM"));
  process.on("unhandledRejection", (reason) => {
    logger.error("server.unhandledRejection", {
      reason: reason?.message || String(reason),
      stack:  reason?.stack,
    });
  });
}

// ─── Setup / management modes ─────────────────────────────────────────────────

function printEvent(event) {
  if (event.type === "log") console.log(`    ${event.message}`);
  else if (event.type === "step") console.log(`[${event.state.toUpperCase()}] ${event.id}${event.message ? ` — ${event.message}` : ""}`);
  else if (event.type === "done" && event.adminUrl) console.log(`\nDone. Admin panel: ${event.adminUrl}`);
}

/** On Windows, re-launch the exe elevated (UAC prompt) when needed. Returns true if relaunched. */
function relaunchElevatedIfNeeded() {
  const { IS_WIN, isElevated } = require("./setup/exec");
  if (!IS_WIN || isElevated() || !process.pkg) return false;
  const { spawn } = require("child_process");
  const exe = process.execPath.replace(/'/g, "''");
  spawn("powershell.exe", [
    "-NoProfile", "-WindowStyle", "Hidden", "-Command",
    `Start-Process -FilePath '${exe}' -ArgumentList '--setup' -Verb RunAs`,
  ], { detached: true, stdio: "ignore", windowsHide: true }).unref();
  return true;
}

async function runSetupConsole() {
  if (relaunchElevatedIfNeeded()) return;
  const { startSetupServer } = require("./setup/setup-server");
  await startSetupServer({ open: !args.includes("--no-browser") });
}

async function runUnattendedInstall() {
  const engine = require("./setup/engine");
  const answersIdx = args.indexOf("--answers");
  if (answersIdx === -1 || !args[answersIdx + 1]) {
    throw new Error("--unattended requires --answers <file.json>");
  }
  const answers = JSON.parse(fs.readFileSync(args[answersIdx + 1], "utf8"));
  await engine.install(answers, printEvent);
}

async function runDoctor() {
  const engine = require("./setup/engine");
  const status = await engine.status();
  console.log(JSON.stringify(status, null, 2));
  const healthy = status.service === "running" && status.health?.status === "ok" && status.mongoReachable !== false;
  console.log(healthy ? "\nAll checks passed." : "\nSome checks failed.");
  return healthy ? 0 : 1;
}

async function runBackupNow() {
  const paths = require("./setup/paths");
  if (!process.env.MONGODB_URI) {
    const configPath = paths.findExistingConfigPath();
    if (!configPath) throw new Error("No installed config found. Use --config <path>.");
    process.env.ISMART_CONFIG_PATH = configPath;
    for (const [key, value] of Object.entries(paths.readConfig(configPath) || {})) {
      if (process.env[key] === undefined) process.env[key] = String(value);
    }
  }
  const { connectDatabase } = require("./config/database");
  const { createBackup } = require("./admin/backup/backup.service");
  await connectDatabase();
  const result = await createBackup({ id: null, role: "admin" });
  handBackupsToServiceUser(paths);
  console.log("Backup created:", result?.name || result);
}

// A root shell running --backup would leave root-owned archives (and a root-owned
// .staging folder) that the service account can no longer list, rotate or delete.
function handBackupsToServiceUser(paths) {
  if (process.platform !== "linux" || typeof process.getuid !== "function" || process.getuid() !== 0) return;
  const backupsDir = process.env.BACKUPS_DIR;
  if (!backupsDir || !fs.existsSync(backupsDir)) return;
  try {
    require("child_process").execFileSync("chown", ["-R", `${paths.LINUX_USER}:${paths.LINUX_USER}`, backupsDir], { stdio: "ignore" });
  } catch (_) {
    // The service user may not exist (manual install); the archive is still valid.
  }
}

function shouldOpenConsoleByDefault() {
  // A double-clicked packaged exe has no config: show the console instead of
  // starting a server that cannot work (or would clash with the installed service).
  return Boolean(process.pkg) &&
    configArgIdx === -1 &&
    !process.env.ISMART_CONFIG_PATH &&
    !process.env.MONGODB_URI;
}

function exitWith(promise) {
  promise
    .then((code) => process.exit(typeof code === "number" ? code : 0))
    .catch((e) => { console.error("Failed:", e.message); process.exit(1); });
}

// ─── Entry point ──────────────────────────────────────────────────────────────

const wantsSetup = args.includes("--setup") || args.includes("--install");

if (args.includes("--uninstall")) {
  exitWith(require("./setup/engine").uninstall({ removeData: args.includes("--remove-data") }, printEvent));
} else if (wantsSetup && args.includes("--unattended")) {
  exitWith(runUnattendedInstall());
} else if (args.includes("--backup")) {
  exitWith(runBackupNow());
} else if (args.includes("--doctor")) {
  exitWith(runDoctor());
} else if (wantsSetup || shouldOpenConsoleByDefault()) {
  runSetupConsole().catch((e) => {
    console.error("Setup console failed:", e.message);
    process.exit(1);
  });
} else {
  // Normal server mode
  attachServerProcessHandlers();
  startServer().catch((error) => {
    require("./utils/logger").error("server.start.failed", { message: error?.message, stack: error?.stack });
    process.exit(1);
  });
}
