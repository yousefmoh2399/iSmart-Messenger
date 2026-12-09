#!/usr/bin/env node
"use strict";

/**
 * Builds the distributable server packages uploaded to GitHub Releases:
 *
 *   release/ismart-server-<version>-windows-x64.zip
 *     ismart-server.exe   (double-click → setup wizard opens in the browser)
 *     winsw.exe           (Windows service wrapper)
 *     admin-web/          (admin panel served at /admin/)
 *
 *   release/ismart-server-<version>-linux-x64.tar.gz
 *     ismart-server, install.sh, admin-web/
 *
 * Usage: node scripts/package-release.js [--admin-web <dir>] [--skip-build] [--allow-missing-admin]
 */

const fs = require("fs");
const path = require("path");
const { spawnSync } = require("child_process");
const { downloadFile } = require("../src/setup/exec");

const ROOT = path.resolve(__dirname, "..");
const args = process.argv.slice(2);
const argValue = (name, fallback) => {
  const index = args.indexOf(name);
  return index !== -1 && args[index + 1] ? args[index + 1] : fallback;
};

const version = require(path.join(ROOT, "package.json")).version;
const adminWeb = path.resolve(argValue("--admin-web", path.join(ROOT, "..", "desktop_app", "build", "web")));
const outRoot = path.join(ROOT, "release");
const WINSW_URL = "https://github.com/winsw/winsw/releases/download/v2.12.0/WinSW-x64.exe";

function run(cmd, cmdArgs, cwd = ROOT) {
  const result = spawnSync(cmd, cmdArgs, { cwd, stdio: "inherit", shell: process.platform === "win32" });
  if (result.status !== 0) throw new Error(`${cmd} ${cmdArgs.join(" ")} failed`);
}

function copyDir(src, dest) {
  fs.mkdirSync(dest, { recursive: true });
  for (const entry of fs.readdirSync(src, { withFileTypes: true })) {
    if (entry.name.endsWith(".symbols")) continue;
    const from = path.join(src, entry.name);
    const to = path.join(dest, entry.name);
    if (entry.isDirectory()) copyDir(from, to);
    else fs.copyFileSync(from, to);
  }
}

function zipDir(srcDir, zipPath) {
  const archiver = require("archiver");
  return new Promise((resolve, reject) => {
    const output = fs.createWriteStream(zipPath);
    const archive = archiver("zip", { zlib: { level: 9 } });
    output.on("close", resolve);
    archive.on("error", reject);
    archive.pipe(output);
    archive.directory(srcDir, path.basename(srcDir));
    archive.finalize();
  });
}

const README_WIN = `iSmart Server ${version} — Windows
========================================
1. Extract this folder anywhere (e.g. Desktop).
2. Double-click ismart-server.exe and accept the Administrator prompt.
3. The setup wizard opens in your browser. Follow the steps.

After install:
- Admin panel:     http://<server-ip>:<port>/admin/
- Server console:  Start Menu → iSmart Server → iSmart Server Console
- CLI:             ismart-server.exe --doctor | --backup | --uninstall

Offline servers: put the MongoDB MSI (mongodb-windows-x86_64-*.msi) in an
"offline" folder next to the exe and it will be used instead of downloading.
`;

const README_LINUX = `iSmart Server ${version} — Linux (x64)
========================================
  tar xzf ismart-server-${version}-linux-x64.tar.gz
  cd ismart-server-${version}-linux-x64
  sudo ./install.sh

The terminal prints a URL (http://<server-ip>:8090/?token=...). Open it from
any PC on the network and finish the setup in the browser.

After install:
- Admin panel:     http://<server-ip>:<port>/admin/
- Server console:  sudo /opt/ismart/ismart-server --setup
- CLI:             sudo /opt/ismart/ismart-server --doctor | --backup | --uninstall
- Logs:            journalctl -u ismart-backend -f
`;

const INSTALL_SH = `#!/bin/sh
set -e
cd "$(dirname "$0")"
if [ "$(id -u)" -ne 0 ]; then
  exec sudo "$0" "$@"
fi
chmod +x ./ismart-server
exec ./ismart-server --setup --no-browser "$@"
`;

function refuseBundledSecrets() {
  // pkg follows the static require() of the Firebase service-account key in
  // push-notification.service.js, so a key left in backend/ would ship inside
  // a public release. Servers get the key through FIREBASE_SERVICE_ACCOUNT_PATH.
  const keys = fs.readdirSync(ROOT).filter((name) => /firebase-adminsdk.*\.json$/i.test(name));
  if (keys.length) {
    throw new Error(
      `Refusing to package: ${keys.join(", ")} would be bundled into the release.\n` +
        "Move it out of backend/ (point FIREBASE_SERVICE_ACCOUNT_PATH at it instead) and run again.",
    );
  }
}

async function main() {
  refuseBundledSecrets();
  if (!fs.existsSync(path.join(adminWeb, "index.html"))) {
    if (!args.includes("--allow-missing-admin")) {
      throw new Error(
        `Admin panel build not found at ${adminWeb}.\n` +
          "Build it first (see docs/BUILD_AND_RELEASE_AR.md) or pass --allow-missing-admin.",
      );
    }
    console.warn(`! Admin web build not found at ${adminWeb} — packages will not include /admin.`);
  }
  if (!args.includes("--skip-build")) {
    run("npx", ["pkg", ".", "--targets", "node22-win-x64", "--compress", "GZip", "--output", "dist/ismart-server.exe"]);
    run("npx", ["pkg", ".", "--targets", "node22-linux-x64", "--compress", "GZip", "--output", "dist/ismart-server"]);
  }
  fs.rmSync(outRoot, { recursive: true, force: true });
  fs.mkdirSync(outRoot, { recursive: true });

  // Windows
  const winDir = path.join(outRoot, `ismart-server-${version}-windows-x64`);
  fs.mkdirSync(winDir, { recursive: true });
  fs.copyFileSync(path.join(ROOT, "dist", "ismart-server.exe"), path.join(winDir, "ismart-server.exe"));
  const winswCache = path.join(ROOT, "dist", "winsw.exe");
  if (!fs.existsSync(winswCache)) {
    console.log("Downloading WinSW...");
    await downloadFile(WINSW_URL, winswCache);
  }
  fs.copyFileSync(winswCache, path.join(winDir, "winsw.exe"));
  if (fs.existsSync(adminWeb)) copyDir(adminWeb, path.join(winDir, "admin-web"));
  fs.writeFileSync(path.join(winDir, "README.txt"), README_WIN.replace(/\n/g, "\r\n"));
  await zipDir(winDir, `${winDir}.zip`);

  // Linux
  const linuxDir = path.join(outRoot, `ismart-server-${version}-linux-x64`);
  fs.mkdirSync(linuxDir, { recursive: true });
  fs.copyFileSync(path.join(ROOT, "dist", "ismart-server"), path.join(linuxDir, "ismart-server"));
  fs.chmodSync(path.join(linuxDir, "ismart-server"), 0o755);
  fs.writeFileSync(path.join(linuxDir, "install.sh"), INSTALL_SH, { mode: 0o755 });
  if (fs.existsSync(adminWeb)) copyDir(adminWeb, path.join(linuxDir, "admin-web"));
  fs.writeFileSync(path.join(linuxDir, "README.txt"), README_LINUX);
  run("tar", ["-czf", `${path.basename(linuxDir)}.tar.gz`, path.basename(linuxDir)], outRoot);

  console.log(`\nRelease packages in ${outRoot}`);
}

main().catch((error) => {
  console.error(error.message);
  process.exit(1);
});
