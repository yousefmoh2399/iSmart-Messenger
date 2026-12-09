"use strict";

/**
 * Default install locations and config-file helpers shared by the setup
 * wizard, the CLI and the running server.
 */

const fs = require("fs");
const path = require("path");
const { IS_WIN } = require("./exec");

const SERVICE_ID = "iSmartBackend";
const LINUX_UNIT = "ismart-backend";
const LINUX_USER = "ismart";
const SETUP_PORT = Number(process.env.ISMART_SETUP_PORT || 8090);

function defaults() {
  if (IS_WIN) {
    const programFiles = process.env.ProgramFiles || "C:\\Program Files";
    const programData = process.env.ProgramData || "C:\\ProgramData";
    return {
      installDir: path.join(programFiles, "iSmart Server"),
      dataDir: path.join(programData, "iSmart"),
      configPath: path.join(programData, "iSmart", "config.json"),
      exeName: "ismart-server.exe",
    };
  }
  return {
    installDir: "/opt/ismart",
    dataDir: "/var/lib/ismart",
    configPath: "/etc/ismart/config.json",
    exeName: "ismart-server",
  };
}

/** Where an existing installation keeps its config, if any. */
function findExistingConfigPath() {
  const candidates = [
    process.env.ISMART_CONFIG_PATH,
    defaults().configPath,
  ].filter(Boolean);
  return candidates.find((candidate) => fs.existsSync(candidate)) || null;
}

function readConfig(configPath) {
  try {
    return JSON.parse(fs.readFileSync(configPath, "utf8"));
  } catch (_) {
    return null;
  }
}

function writeConfig(configPath, config) {
  fs.mkdirSync(path.dirname(configPath), { recursive: true });
  const tempPath = `${configPath}.tmp`;
  fs.writeFileSync(tempPath, `${JSON.stringify(config, null, 2)}\n`, { encoding: "utf8", mode: 0o600 });
  fs.renameSync(tempPath, configPath);
}

/** Config values that are safe to show in the browser (no secrets). */
function sanitizeConfig(config) {
  if (!config) return null;
  const hidden = /SECRET|PASSWORD|TOKEN/i;
  const result = {};
  for (const [key, value] of Object.entries(config)) {
    if (hidden.test(key)) continue;
    if (key === "MONGODB_URI") {
      result[key] = String(value).replace(/\/\/([^@/]+)@/, "//***@");
      continue;
    }
    result[key] = value;
  }
  return result;
}

/** The directory the packaged executable runs from (or the backend root in dev). */
function bundleDir() {
  return process.pkg
    ? path.dirname(process.execPath)
    : path.resolve(__dirname, "..", "..");
}

/**
 * Finds the admin panel web build (the desktop app's Flutter web build).
 * Looks next to the executable first, then the repo layout used in development.
 */
function findAdminWebDir(extra = []) {
  const candidates = [
    ...extra,
    process.env.ADMIN_WEB_DIR,
    path.join(bundleDir(), "admin-web"),
    path.resolve(__dirname, "..", "..", "admin-web"),
    path.resolve(__dirname, "..", "..", "..", "desktop_app", "build", "web"),
  ].filter(Boolean);
  return candidates.find((dir) => fs.existsSync(path.join(dir, "index.html"))) || null;
}

module.exports = {
  SERVICE_ID,
  LINUX_UNIT,
  LINUX_USER,
  SETUP_PORT,
  defaults,
  findExistingConfigPath,
  readConfig,
  writeConfig,
  sanitizeConfig,
  bundleDir,
  findAdminWebDir,
};
