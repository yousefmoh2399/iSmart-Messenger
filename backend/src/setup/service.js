"use strict";

/**
 * Registers the backend as an OS service.
 *
 * Windows: a Node executable cannot be registered directly with sc.exe —
 * it never answers the Service Control Manager, so Windows kills it with
 * error 1053. We use WinSW (a tiny MIT-licensed service wrapper) instead,
 * which also gives log rotation and restart-on-failure.
 *
 * Linux: a hardened systemd unit running as a dedicated system user.
 */

const fs = require("fs");
const os = require("os");
const path = require("path");
const { IS_WIN, runCommand, downloadFile, waitFor } = require("./exec");
const { SERVICE_ID, LINUX_UNIT, LINUX_USER, bundleDir } = require("./paths");

const WINSW_URL = "https://github.com/winsw/winsw/releases/download/v2.12.0/WinSW-x64.exe";

function xmlEscape(value) {
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function winswPaths(installDir) {
  return {
    exe: path.join(installDir, `${SERVICE_ID}.exe`),
    xml: path.join(installDir, `${SERVICE_ID}.xml`),
  };
}

async function obtainWinsw(installDir, log) {
  const { exe } = winswPaths(installDir);
  if (fs.existsSync(exe)) return exe;
  const bundled = ["winsw.exe", "WinSW-x64.exe", `${SERVICE_ID}.exe`]
    .map((name) => path.join(bundleDir(), name))
    .find((candidate) => fs.existsSync(candidate));
  if (bundled) {
    fs.copyFileSync(bundled, exe);
    return exe;
  }
  log("Downloading WinSW service wrapper...");
  await downloadFile(WINSW_URL, exe);
  return exe;
}

async function removeLegacyWindowsService(log) {
  // Earlier installers registered the exe directly with sc.exe (broken: error 1053).
  const query = await runCommand("sc.exe", ["qc", SERVICE_ID]);
  if (query.code !== 0) return;
  if (/BINARY_PATH_NAME.*--config/i.test(query.stdout) && !/iSmartBackend\.exe/i.test(query.stdout)) {
    log("Removing the old (broken) service registration...");
    await runCommand("sc.exe", ["stop", SERVICE_ID]);
    await runCommand("sc.exe", ["delete", SERVICE_ID]);
    await waitFor(async () => (await runCommand("sc.exe", ["query", SERVICE_ID])).code !== 0, {
      timeoutMs: 15000,
      intervalMs: 1000,
    });
  }
}

async function installWindowsService({ installDir, exePath, configPath, dataDir, dependsOnMongo }, log) {
  await removeLegacyWindowsService(log);
  const wrapper = await obtainWinsw(installDir, log);
  const { xml } = winswPaths(installDir);
  const logDir = path.join(dataDir, "logs");
  fs.mkdirSync(logDir, { recursive: true });

  const lines = [
    "<service>",
    `  <id>${SERVICE_ID}</id>`,
    "  <name>iSmart Messenger Server</name>",
    "  <description>iSmart Messenger backend API, chat and admin panel.</description>",
    `  <executable>${xmlEscape(exePath)}</executable>`,
    `  <arguments>--config "${xmlEscape(configPath)}"</arguments>`,
    `  <workingdirectory>${xmlEscape(dataDir)}</workingdirectory>`,
    "  <startmode>Automatic</startmode>",
    "  <delayedAutoStart>true</delayedAutoStart>",
    dependsOnMongo ? "  <depend>MongoDB</depend>" : null,
    '  <onfailure action="restart" delay="5 sec"/>',
    '  <onfailure action="restart" delay="15 sec"/>',
    '  <onfailure action="restart" delay="60 sec"/>',
    "  <resetfailure>1 hour</resetfailure>",
    "  <stoptimeout>25 sec</stoptimeout>",
    `  <logpath>${xmlEscape(logDir)}</logpath>`,
    '  <log mode="roll-by-size">',
    "    <sizeThreshold>10240</sizeThreshold>",
    "    <keepFiles>8</keepFiles>",
    "  </log>",
    '  <env name="NODE_ENV" value="production"/>',
    `  <env name="ISMART_CONFIG_PATH" value="${xmlEscape(configPath)}"/>`,
    "</service>",
  ].filter(Boolean);
  fs.writeFileSync(xml, `${lines.join("\r\n")}\r\n`, "utf8");

  const state = await serviceStatus();
  if (state !== "missing") {
    await runCommand(wrapper, ["stop"], { timeoutMs: 60000 });
    await runCommand(wrapper, ["uninstall"], { timeoutMs: 60000 });
  }
  const install = await runCommand(wrapper, ["install"], { timeoutMs: 60000 });
  if (install.code !== 0) {
    throw new Error(`Service install failed: ${install.stdout}${install.stderr}`);
  }
  const start = await runCommand(wrapper, ["start"], { timeoutMs: 90000 });
  if (start.code !== 0) {
    throw new Error(`Service start failed: ${start.stdout}${start.stderr}. Logs: ${logDir}`);
  }
  log(`Windows service "${SERVICE_ID}" installed and started.`);
}

async function installLinuxService({ installDir, exePath, configPath, dataDir }, log) {
  const idCheck = await runCommand("id", [LINUX_USER]);
  if (idCheck.code !== 0) {
    const created = await runCommand("useradd", [
      "--system", "--no-create-home", "--home-dir", dataDir, "--shell", "/usr/sbin/nologin", LINUX_USER,
    ]);
    if (created.code !== 0) throw new Error(`Could not create user ${LINUX_USER}: ${created.stderr}`);
  }
  await runCommand("chown", ["-R", `${LINUX_USER}:${LINUX_USER}`, dataDir]);
  await runCommand("chown", ["-R", `${LINUX_USER}:${LINUX_USER}`, path.dirname(configPath)]);
  await runCommand("chmod", ["700", path.dirname(configPath)]);
  await runCommand("chmod", ["600", configPath]);
  await runCommand("chmod", ["755", exePath]);

  const unit = [
    "[Unit]",
    "Description=iSmart Messenger Server (API, chat, admin panel)",
    "After=network-online.target mongod.service redis-server.service redis.service",
    "Wants=network-online.target",
    "",
    "[Service]",
    "Type=simple",
    `User=${LINUX_USER}`,
    `Group=${LINUX_USER}`,
    `ExecStart=${exePath} --config ${configPath}`,
    `WorkingDirectory=${dataDir}`,
    "Environment=NODE_ENV=production",
    `Environment=ISMART_CONFIG_PATH=${configPath}`,
    "Restart=always",
    "RestartSec=5",
    "TimeoutStopSec=25",
    "LimitNOFILE=65536",
    "NoNewPrivileges=true",
    "PrivateTmp=true",
    "ProtectSystem=full",
    // The server rewrites its config once to drop the bootstrap admin password.
    `ReadWritePaths=${path.dirname(configPath)} ${dataDir}`,
    "",
    "[Install]",
    "WantedBy=multi-user.target",
    "",
  ].join("\n");
  fs.writeFileSync(`/etc/systemd/system/${LINUX_UNIT}.service`, unit);
  for (const args of [["daemon-reload"], ["enable", LINUX_UNIT], ["restart", LINUX_UNIT]]) {
    const result = await runCommand("systemctl", args);
    if (result.code !== 0) throw new Error(`systemctl ${args.join(" ")} failed: ${result.stderr}`);
  }
  log(`systemd unit "${LINUX_UNIT}" installed and started.`);
}

function installService(options, log) {
  return IS_WIN ? installWindowsService(options, log) : installLinuxService(options, log);
}

/** "running" | "stopped" | "missing" | "other" */
async function serviceStatus() {
  if (IS_WIN) {
    const result = await runCommand("sc.exe", ["query", SERVICE_ID]);
    if (result.code !== 0) return "missing";
    if (/RUNNING/.test(result.stdout)) return "running";
    if (/STOPPED/.test(result.stdout)) return "stopped";
    return "other";
  }
  const exists = fs.existsSync(`/etc/systemd/system/${LINUX_UNIT}.service`);
  if (!exists) return "missing";
  const result = await runCommand("systemctl", ["is-active", LINUX_UNIT]);
  const state = result.stdout.trim();
  if (state === "active") return "running";
  if (state === "inactive" || state === "failed") return "stopped";
  return "other";
}

async function controlService(action, installDir) {
  if (!["start", "stop", "restart"].includes(action)) throw new Error("Unknown action");
  let result;
  if (IS_WIN) {
    const { exe } = winswPaths(installDir);
    result = fs.existsSync(exe)
      ? await runCommand(exe, [action], { timeoutMs: 90000 })
      : await runCommand("sc.exe", [action === "restart" ? "stop" : action, SERVICE_ID]);
  } else {
    result = await runCommand("systemctl", [action, LINUX_UNIT], { timeoutMs: 90000 });
  }
  if (result.code !== 0) throw new Error(`${action} failed: ${result.stdout}${result.stderr}`);
}

async function uninstallService(installDir) {
  if (IS_WIN) {
    const { exe } = winswPaths(installDir);
    if (fs.existsSync(exe)) {
      await runCommand(exe, ["stop"], { timeoutMs: 60000 });
      await runCommand(exe, ["uninstall"], { timeoutMs: 60000 });
    } else {
      await runCommand("sc.exe", ["stop", SERVICE_ID]);
      await runCommand("sc.exe", ["delete", SERVICE_ID]);
    }
    return;
  }
  await runCommand("systemctl", ["disable", "--now", LINUX_UNIT]);
  fs.rmSync(`/etc/systemd/system/${LINUX_UNIT}.service`, { force: true });
  await runCommand("systemctl", ["daemon-reload"]);
}

/** Last lines of the service log, for the management console. */
async function readServiceLogs(dataDir, lines = 200) {
  if (!IS_WIN) {
    const result = await runCommand("journalctl", ["-u", LINUX_UNIT, "-n", String(lines), "--no-pager", "-o", "cat"]);
    return result.stdout || result.stderr;
  }
  const logDir = path.join(dataDir, "logs");
  try {
    const files = fs.readdirSync(logDir)
      .filter((name) => /\.(out|err)\.log$/i.test(name))
      .map((name) => ({ name, mtime: fs.statSync(path.join(logDir, name)).mtimeMs }))
      .sort((a, b) => b.mtime - a.mtime);
    if (!files.length) return "";
    const text = fs.readFileSync(path.join(logDir, files[0].name), "utf8");
    return text.split(/\r?\n/).slice(-lines).join(os.EOL);
  } catch (_) {
    return "";
  }
}

module.exports = {
  installService,
  serviceStatus,
  controlService,
  uninstallService,
  readServiceLogs,
};
