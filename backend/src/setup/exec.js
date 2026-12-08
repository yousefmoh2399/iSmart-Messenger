"use strict";

/**
 * Process, network and download helpers used by the setup engine.
 *
 * Every helper reports a real result (exit code / HTTP status) so the engine
 * never claims success for a step that silently failed.
 */

const fs = require("fs");
const net = require("net");
const os = require("os");
const path = require("path");
const crypto = require("crypto");
const { spawn, spawnSync } = require("child_process");

const IS_WIN = process.platform === "win32";
const IS_LINUX = process.platform === "linux";

/**
 * Runs a command and streams its output line by line.
 * Resolves with { code, stdout, stderr } and never rejects.
 */
function runCommand(file, args = [], { onLine, timeoutMs = 0, env, cwd, shell = false, input } = {}) {
  return new Promise((resolve) => {
    let stdout = "";
    let stderr = "";
    let settled = false;
    let child;
    try {
      child = spawn(file, args, {
        shell,
        cwd,
        env: { ...process.env, ...(env || {}) },
        windowsHide: true,
      });
    } catch (error) {
      resolve({ code: -1, stdout: "", stderr: error.message });
      return;
    }

    const finish = (code) => {
      if (settled) return;
      settled = true;
      if (timer) clearTimeout(timer);
      resolve({ code, stdout, stderr });
    };

    const splitter = (kind) => {
      let buffered = "";
      return (chunk) => {
        const text = chunk.toString("utf8");
        if (kind === "out") stdout += text;
        else stderr += text;
        if (!onLine) return;
        buffered += text;
        const lines = buffered.split(/\r?\n/);
        buffered = lines.pop();
        for (const line of lines) {
          if (line.trim()) onLine(line);
        }
      };
    };

    child.stdout?.on("data", splitter("out"));
    child.stderr?.on("data", splitter("err"));
    child.on("error", (error) => {
      stderr += error.message;
      finish(-1);
    });
    child.on("close", (code) => finish(code ?? -1));

    if (input !== undefined) {
      child.stdin?.end(input);
    }

    const timer = timeoutMs > 0
      ? setTimeout(() => {
          stderr += `\nTimed out after ${Math.round(timeoutMs / 1000)}s`;
          try { child.kill(); } catch (_) {}
          finish(-1);
        }, timeoutMs)
      : null;
  });
}

/** Runs a shell command (Linux: sh -c, Windows: cmd /c). */
function runShell(command, options = {}) {
  if (IS_WIN) {
    return runCommand("cmd.exe", ["/d", "/s", "/c", command], options);
  }
  return runCommand("/bin/sh", ["-c", command], options);
}

/** Runs a PowerShell script block (Windows only). */
function runPowerShell(script, options = {}) {
  return runCommand(
    "powershell.exe",
    ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", script],
    options,
  );
}

function commandExists(name) {
  const probe = IS_WIN
    ? spawnSync("where", [name], { windowsHide: true })
    : spawnSync("/bin/sh", ["-c", `command -v ${name}`]);
  return probe.status === 0;
}

function isElevated() {
  if (IS_WIN) {
    const result = spawnSync("net", ["session"], { windowsHide: true, stdio: "ignore" });
    return result.status === 0;
  }
  return typeof process.getuid === "function" && process.getuid() === 0;
}

function isPortOpen(host, port, timeoutMs = 2000) {
  return new Promise((resolve) => {
    const socket = new net.Socket();
    const done = (value) => {
      socket.destroy();
      resolve(value);
    };
    socket.setTimeout(timeoutMs);
    socket.once("connect", () => done(true));
    socket.once("timeout", () => done(false));
    socket.once("error", () => done(false));
    socket.connect(port, host);
  });
}

/** True when nothing is listening on the port and we are allowed to bind it. */
function isPortFree(port, host = "0.0.0.0") {
  return new Promise((resolve) => {
    const server = net.createServer();
    server.once("error", () => resolve(false));
    server.once("listening", () => server.close(() => resolve(true)));
    server.listen(port, host);
  });
}

async function waitFor(check, { timeoutMs = 60000, intervalMs = 1500 } = {}) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      if (await check()) return true;
    } catch (_) {}
    await sleep(intervalMs);
  }
  return false;
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/**
 * Downloads a URL to `dest`, following redirects (absolute and relative).
 * Writes to a temp file first and only renames it after a complete 2xx body,
 * so a failed download never leaves a truncated installer behind.
 */
function downloadFile(url, dest, { onProgress, timeoutMs = 30 * 60 * 1000, redirects = 8 } = {}) {
  return new Promise((resolve, reject) => {
    const tempPath = `${dest}.part`;
    const lib = url.startsWith("https:") ? require("https") : require("http");
    const req = lib.get(url, { headers: { "User-Agent": "iSmart-Server-Setup" } }, (res) => {
      const status = res.statusCode || 0;
      if ([301, 302, 303, 307, 308].includes(status) && res.headers.location) {
        res.resume();
        if (redirects <= 0) {
          reject(new Error("Too many redirects"));
          return;
        }
        const next = new URL(res.headers.location, url).toString();
        downloadFile(next, dest, { onProgress, timeoutMs, redirects: redirects - 1 }).then(resolve, reject);
        return;
      }
      if (status < 200 || status >= 300) {
        res.resume();
        reject(new Error(`HTTP ${status} while downloading ${url}`));
        return;
      }
      const total = Number(res.headers["content-length"] || 0);
      let received = 0;
      let lastReport = 0;
      fs.mkdirSync(path.dirname(dest), { recursive: true });
      const file = fs.createWriteStream(tempPath);
      res.on("data", (chunk) => {
        received += chunk.length;
        const now = Date.now();
        if (onProgress && now - lastReport > 1000) {
          lastReport = now;
          onProgress(received, total);
        }
      });
      res.pipe(file);
      file.on("finish", () => {
        file.close(() => {
          if (total && received < total) {
            fs.rmSync(tempPath, { force: true });
            reject(new Error(`Download incomplete (${received}/${total} bytes)`));
            return;
          }
          fs.renameSync(tempPath, dest);
          resolve(dest);
        });
      });
      file.on("error", (error) => {
        fs.rmSync(tempPath, { force: true });
        reject(error);
      });
      res.on("error", (error) => {
        fs.rmSync(tempPath, { force: true });
        reject(error);
      });
    });
    req.on("error", reject);
    req.setTimeout(timeoutMs, () => req.destroy(new Error("Download timed out")));
  });
}

function httpJson(method, url, body, timeoutMs = 8000) {
  return new Promise((resolve, reject) => {
    const lib = url.startsWith("https:") ? require("https") : require("http");
    const payload = body === undefined ? null : Buffer.from(JSON.stringify(body));
    const req = lib.request(
      url,
      {
        method,
        headers: payload
          ? { "Content-Type": "application/json", "Content-Length": payload.length }
          : {},
        rejectUnauthorized: false,
      },
      (res) => {
        const chunks = [];
        res.on("data", (c) => chunks.push(c));
        res.on("end", () => {
          const text = Buffer.concat(chunks).toString("utf8");
          let json = null;
          try { json = JSON.parse(text); } catch (_) {}
          resolve({ status: res.statusCode || 0, json, text });
        });
      },
    );
    req.on("error", reject);
    req.setTimeout(timeoutMs, () => req.destroy(new Error("Request timed out")));
    if (payload) req.write(payload);
    req.end();
  });
}

function generateSecret(bytes = 48) {
  return crypto.randomBytes(bytes).toString("base64url");
}

function localIPv4Addresses() {
  const result = [];
  for (const entries of Object.values(os.networkInterfaces())) {
    for (const entry of entries || []) {
      if (entry.family === "IPv4" && !entry.internal) result.push(entry.address);
    }
  }
  return result;
}

function freeDiskBytes(dir) {
  try {
    if (typeof fs.statfsSync !== "function") return null;
    let probe = path.resolve(dir);
    while (!fs.existsSync(probe)) {
      const parent = path.dirname(probe);
      if (parent === probe) break;
      probe = parent;
    }
    const stats = fs.statfsSync(probe);
    return Number(stats.bavail) * Number(stats.bsize);
  } catch (_) {
    return null;
  }
}

module.exports = {
  IS_WIN,
  IS_LINUX,
  runCommand,
  runShell,
  runPowerShell,
  commandExists,
  isElevated,
  isPortOpen,
  isPortFree,
  waitFor,
  sleep,
  downloadFile,
  httpJson,
  generateSecret,
  localIPv4Addresses,
  freeDiskBytes,
};
