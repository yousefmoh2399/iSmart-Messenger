"use strict";

/**
 * Installs and verifies the services the backend depends on:
 * MongoDB (required), MongoDB Database Tools, Redis (optional) and the
 * firewall rule for the API port. Windows and Linux are both supported.
 *
 * Every install step verifies the result (service running / port reachable)
 * instead of assuming a command worked.
 */

const fs = require("fs");
const os = require("os");
const path = require("path");
const {
  IS_WIN,
  IS_LINUX,
  runCommand,
  runShell,
  commandExists,
  isPortOpen,
  waitFor,
  downloadFile,
} = require("./exec");
const { bundleDir } = require("./paths");

const MONGO_WIN_MSI =
  "https://fastdl.mongodb.org/windows/mongodb-windows-x86_64-7.0.14-signed.msi";
// MongoDB 7.0 needs Windows 10 1809 / Server 2019 (build 17763) or newer;
// 6.0 still supports Windows Server 2016.
const MONGO_WIN_LEGACY_MSI =
  "https://fastdl.mongodb.org/windows/mongodb-windows-x86_64-6.0.20-signed.msi";

function windowsBuildNumber(release = os.release()) {
  const build = Number(String(release).split(".")[2]);
  return Number.isFinite(build) ? build : 0;
}

function mongoWindowsMsiUrl(release = os.release()) {
  const build = windowsBuildNumber(release);
  return build > 0 && build < 17763 ? MONGO_WIN_LEGACY_MSI : MONGO_WIN_MSI;
}
const MONGO_TOOLS_WIN_MSI =
  "https://fastdl.mongodb.org/tools/db/mongodb-database-tools-windows-x86_64-100.10.0.msi";
const REDIS_WIN_MSI =
  "https://github.com/tporadowski/redis/releases/download/v5.0.14.1/Redis-x64-5.0.14.1.msi";
const MONGO_LINUX_SERIES = "8.0";

// ─── MongoDB ──────────────────────────────────────────────────────────────────

function parseMongoHostPort(uri) {
  try {
    const withoutScheme = String(uri).replace(/^mongodb(\+srv)?:\/\//, "");
    const hostPart = withoutScheme.split("/")[0].split("@").pop().split(",")[0];
    const [host, port] = hostPart.split(":");
    return { host: host || "127.0.0.1", port: Number(port || 27017) };
  } catch (_) {
    return { host: "127.0.0.1", port: 27017 };
  }
}

/** Connects with the real driver and runs a ping: proves the URI works end to end. */
async function testMongoUri(uri, timeoutMs = 6000) {
  const mongoose = require("mongoose");
  const connection = mongoose.createConnection(uri, {
    serverSelectionTimeoutMS: timeoutMs,
    connectTimeoutMS: timeoutMs,
  });
  try {
    await connection.asPromise();
    await connection.db.admin().ping();
    let version = null;
    try {
      version = (await connection.db.admin().serverInfo()).version;
    } catch (_) {}
    return { ok: true, version };
  } catch (error) {
    return { ok: false, error: error.message };
  } finally {
    try { await connection.close(); } catch (_) {}
  }
}

function linuxDistro() {
  const info = {};
  try {
    for (const line of fs.readFileSync("/etc/os-release", "utf8").split("\n")) {
      const match = line.match(/^([A-Z_]+)=(.*)$/);
      if (match) info[match[1]] = match[2].replace(/^"|"$/g, "");
    }
  } catch (_) {}
  return {
    id: (info.ID || "").toLowerCase(),
    like: (info.ID_LIKE || "").toLowerCase(),
    codename: info.VERSION_CODENAME || info.UBUNTU_CODENAME || "",
    versionId: info.VERSION_ID || "",
    pretty: info.PRETTY_NAME || "Linux",
  };
}

/**
 * MongoDB 5+ needs AVX on x86-64. Proxmox/ESXi VMs with the default
 * "kvm64"/"qemu64" CPU type hide AVX, which makes mongod crash at start.
 */
function cpuSupportsAvx() {
  if (!IS_LINUX || os.arch() !== "x64") return true;
  try {
    return /\bavx\b/.test(fs.readFileSync("/proc/cpuinfo", "utf8"));
  } catch (_) {
    return true;
  }
}

async function windowsServiceState(name) {
  const result = await runCommand("sc.exe", ["query", name]);
  if (result.code !== 0) return "missing";
  if (/RUNNING/.test(result.stdout)) return "running";
  if (/STOPPED/.test(result.stdout)) return "stopped";
  return "other";
}

/** Looks for an installer the admin dropped next to the exe (offline servers). */
function findOfflineInstaller(pattern) {
  const dirs = [path.join(bundleDir(), "offline"), bundleDir()];
  for (const dir of dirs) {
    try {
      const match = fs.readdirSync(dir).find((name) => pattern.test(name));
      if (match) return path.join(dir, match);
    } catch (_) {}
  }
  return null;
}

async function obtainInstaller(url, pattern, log) {
  const offline = findOfflineInstaller(pattern);
  if (offline) {
    log(`Using offline installer: ${offline}`);
    return offline;
  }
  const dest = path.join(os.tmpdir(), "ismart-setup", path.basename(new URL(url).pathname));
  if (fs.existsSync(dest)) return dest;
  log(`Downloading ${path.basename(dest)} ...`);
  await downloadFile(url, dest, {
    onProgress: (received, total) => {
      const mb = (n) => (n / 1048576).toFixed(0);
      log(total ? `  ${mb(received)} / ${mb(total)} MB` : `  ${mb(received)} MB`);
    },
  });
  return dest;
}

async function msiInstall(msiPath, properties, log) {
  const logFile = path.join(os.tmpdir(), "ismart-setup", `${path.basename(msiPath)}.log`);
  const result = await runCommand(
    "msiexec.exe",
    ["/i", msiPath, "/qn", "/norestart", "/l*v", logFile, ...properties],
    { timeoutMs: 20 * 60 * 1000 },
  );
  // 0 = success, 3010 = success but reboot required, 1638 = already installed.
  if (![0, 3010, 1638].includes(result.code)) {
    throw new Error(`msiexec failed with code ${result.code}. See ${logFile}`);
  }
  log(`Installed ${path.basename(msiPath)}`);
}

async function ensureMongoWindows(log) {
  let state = await windowsServiceState("MongoDB");
  if (state === "missing") {
    if (windowsBuildNumber() > 0 && windowsBuildNumber() < 14393) {
      throw new Error(
        "This Windows version is too old for MongoDB. Use Windows Server 2016 or newer, " +
        "or point the installer at an existing MongoDB server.",
      );
    }
    const msi = await obtainInstaller(mongoWindowsMsiUrl(), /^mongodb-windows-.*\.msi$/i, log);
    log("Installing MongoDB Server as a Windows service (this can take a few minutes)...");
    // ServerService registers the "MongoDB" Windows service (ServerNoService does not).
    await msiInstall(msi, ['ADDLOCAL=ServerService', 'SHOULD_INSTALL_COMPASS=0'], log);
    state = await windowsServiceState("MongoDB");
    if (state === "missing") {
      throw new Error("MongoDB was installed but its Windows service was not registered.");
    }
  }
  if (state !== "running") {
    log("Starting MongoDB service...");
    await runCommand("sc.exe", ["config", "MongoDB", "start=", "auto"]);
    await runCommand("sc.exe", ["start", "MongoDB"]);
  }
}

async function ensureMongoToolsWindows(log) {
  const known = [
    "C:\\Program Files\\MongoDB\\Tools\\100\\bin\\mongodump.exe",
  ];
  if (commandExists("mongodump") || known.some((p) => fs.existsSync(p))) return;
  try {
    const msi = await obtainInstaller(MONGO_TOOLS_WIN_MSI, /^mongodb-database-tools-.*\.msi$/i, log);
    await msiInstall(msi, [], log);
  } catch (error) {
    // Backups use the built-in engine; the tools are only a convenience.
    log(`Warning: MongoDB Database Tools not installed (${error.message}).`);
  }
}

async function aptRun(command, log) {
  const result = await runShell(command, {
    onLine: log,
    env: { DEBIAN_FRONTEND: "noninteractive" },
    timeoutMs: 20 * 60 * 1000,
  });
  if (result.code !== 0) {
    throw new Error(`Command failed (${result.code}): ${command}\n${result.stderr.slice(-800)}`);
  }
}

async function ensureMongoLinux(log) {
  if (!cpuSupportsAvx()) {
    throw new Error(
      "This CPU does not expose AVX, which MongoDB 5+ requires. " +
      "On Proxmox set the VM CPU type to 'host' (or x86-64-v3); on ESXi enable " +
      "'Expose hardware assisted virtualization' / a newer EVC mode. Or use an external MongoDB.",
    );
  }
  const distro = linuxDistro();
  const isDebianFamily = ["ubuntu", "debian"].includes(distro.id) || /debian|ubuntu/.test(distro.like);
  const isRhelFamily = /rhel|centos|fedora/.test(`${distro.id} ${distro.like}`);
  const series = MONGO_LINUX_SERIES;
  log(`Detected ${distro.pretty}`);

  if (!commandExists("mongod")) {
    if (isDebianFamily) {
      const isUbuntu = distro.id === "ubuntu" || distro.like.includes("ubuntu");
      const supported = isUbuntu ? ["focal", "jammy", "noble"] : ["bookworm"];
      const codename = supported.includes(distro.codename)
        ? distro.codename
        : supported[supported.length - 1];
      const repo = isUbuntu
        ? `deb [ arch=amd64,arm64 signed-by=/usr/share/keyrings/mongodb-server-${series}.gpg ] https://repo.mongodb.org/apt/ubuntu ${codename}/mongodb-org/${series} multiverse`
        : `deb [ signed-by=/usr/share/keyrings/mongodb-server-${series}.gpg ] https://repo.mongodb.org/apt/debian ${codename}/mongodb-org/${series} main`;
      await aptRun("apt-get update -qq && apt-get install -y -qq gnupg curl ca-certificates", log);
      await aptRun(
        `curl -fsSL https://www.mongodb.org/static/pgp/server-${series}.asc | gpg --batch --yes --dearmor -o /usr/share/keyrings/mongodb-server-${series}.gpg`,
        log,
      );
      fs.writeFileSync(`/etc/apt/sources.list.d/mongodb-org-${series}.list`, `${repo}\n`);
      await aptRun("apt-get update -qq && apt-get install -y -qq mongodb-org", log);
    } else if (isRhelFamily) {
      const major = String(distro.versionId).split(".")[0] || "9";
      fs.writeFileSync(
        `/etc/yum.repos.d/mongodb-org-${series}.repo`,
        [
          `[mongodb-org-${series}]`,
          `name=MongoDB Repository`,
          `baseurl=https://repo.mongodb.org/yum/redhat/${major}/mongodb-org/${series}/x86_64/`,
          "gpgcheck=1",
          "enabled=1",
          `gpgkey=https://pgp.mongodb.com/server-${series}.asc`,
          "",
        ].join("\n"),
      );
      await aptRun("dnf install -y mongodb-org || yum install -y mongodb-org", log);
    } else {
      throw new Error(`Automatic MongoDB install is not supported on ${distro.pretty}. Install MongoDB manually or use an external MongoDB URI.`);
    }
  }
  await aptRun("systemctl daemon-reload && systemctl enable mongod && systemctl restart mongod", log);
}

async function ensureLocalMongo(uri, log) {
  const { host, port } = parseMongoHostPort(uri);
  if (await isPortOpen(host, port)) {
    log(`MongoDB already reachable on ${host}:${port}`);
  } else if (IS_WIN) {
    await ensureMongoWindows(log);
  } else if (IS_LINUX) {
    await ensureMongoLinux(log);
  } else {
    throw new Error("Automatic MongoDB install is only supported on Windows and Linux.");
  }
  log("Waiting for MongoDB to accept connections...");
  const up = await waitFor(() => isPortOpen(host, port), { timeoutMs: 120000 });
  if (!up) {
    const hint = IS_LINUX ? " Check: journalctl -u mongod -n 50" : " Check the MongoDB service in services.msc";
    throw new Error(`MongoDB did not start on ${host}:${port}.${hint}`);
  }
  const test = await testMongoUri(uri, 10000);
  if (!test.ok) throw new Error(`MongoDB is listening but the connection failed: ${test.error}`);
  log(`MongoDB ${test.version || ""} is ready.`);
  if (IS_WIN) await ensureMongoToolsWindows(log);
}

// ─── Redis (optional) ─────────────────────────────────────────────────────────

async function ensureLocalRedis(log) {
  if (await isPortOpen("127.0.0.1", 6379)) {
    log("Redis already running on 127.0.0.1:6379");
    return true;
  }
  if (IS_WIN) {
    const state = await windowsServiceState("Redis");
    if (state === "missing") {
      const msi = await obtainInstaller(REDIS_WIN_MSI, /^redis-.*\.msi$/i, log);
      await msiInstall(msi, ["ADD_FIREWALL_RULE=0"], log);
    }
    await runCommand("sc.exe", ["config", "Redis", "start=", "auto"]);
    await runCommand("sc.exe", ["start", "Redis"]);
  } else if (IS_LINUX) {
    const distro = linuxDistro();
    if (/rhel|centos|fedora/.test(`${distro.id} ${distro.like}`)) {
      await aptRun("dnf install -y redis || yum install -y redis", log);
      await aptRun("systemctl enable --now redis", log);
    } else {
      await aptRun("apt-get install -y -qq redis-server", log);
      await aptRun("systemctl enable --now redis-server", log);
    }
  }
  const up = await waitFor(() => isPortOpen("127.0.0.1", 6379), { timeoutMs: 45000 });
  if (!up) throw new Error("Redis did not start on 127.0.0.1:6379");
  log("Redis is ready.");
  return true;
}

// ─── Firewall ─────────────────────────────────────────────────────────────────

async function openFirewallPort(port, log) {
  if (IS_WIN) {
    const name = "iSmart Server API";
    await runCommand("netsh", ["advfirewall", "firewall", "delete", "rule", `name=${name}`]);
    const result = await runCommand("netsh", [
      "advfirewall", "firewall", "add", "rule",
      `name=${name}`, "dir=in", "action=allow", "protocol=TCP", `localport=${port}`,
    ]);
    if (result.code !== 0) throw new Error(`Could not add firewall rule: ${result.stdout}${result.stderr}`);
    log(`Windows Firewall: TCP ${port} allowed.`);
    return;
  }
  if (commandExists("ufw")) {
    const status = await runCommand("ufw", ["status"]);
    if (/Status: active/i.test(status.stdout)) {
      await runCommand("ufw", ["allow", `${port}/tcp`]);
      log(`ufw: TCP ${port} allowed.`);
    }
  }
  if (commandExists("firewall-cmd")) {
    const state = await runCommand("firewall-cmd", ["--state"]);
    if (state.code === 0) {
      await runCommand("firewall-cmd", ["--permanent", `--add-port=${port}/tcp`]);
      await runCommand("firewall-cmd", ["--reload"]);
      log(`firewalld: TCP ${port} allowed.`);
    }
  }
}

async function closeFirewallPort(port) {
  if (IS_WIN) {
    await runCommand("netsh", ["advfirewall", "firewall", "delete", "rule", "name=iSmart Server API"]);
    return;
  }
  if (commandExists("ufw")) await runCommand("ufw", ["delete", "allow", `${port}/tcp`]);
  if (commandExists("firewall-cmd")) {
    await runCommand("firewall-cmd", ["--permanent", `--remove-port=${port}/tcp`]);
    await runCommand("firewall-cmd", ["--reload"]);
  }
}

module.exports = {
  parseMongoHostPort,
  mongoWindowsMsiUrl,
  testMongoUri,
  linuxDistro,
  cpuSupportsAvx,
  windowsServiceState,
  ensureLocalMongo,
  ensureLocalRedis,
  openFirewallPort,
  closeFirewallPort,
};
