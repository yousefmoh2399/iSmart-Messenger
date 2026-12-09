"use strict";

/**
 * Setup & management console served over HTTP.
 *
 * - Windows: binds to 127.0.0.1 and opens the default browser automatically.
 * - Linux:   binds to all interfaces (headless servers, like Proxmox/ESXi
 *            consoles) and prints the URLs on the terminal.
 *
 * Access always requires a random one-time token embedded in the printed URL;
 * it is exchanged for an HttpOnly cookie on first visit.
 */

const fs = require("fs");
const http = require("http");
const path = require("path");
const crypto = require("crypto");
const { IS_WIN, localIPv4Addresses, isPortFree, runCommand } = require("./exec");
const paths = require("./paths");
const engine = require("./engine");
const deps = require("./deps");
const service = require("./service");
const { isElevated } = require("./exec");

const MAX_BODY = 64 * 1024;

function readBody(req) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on("data", (chunk) => {
      size += chunk.length;
      if (size > MAX_BODY) {
        reject(new Error("Body too large"));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      try {
        resolve(chunks.length ? JSON.parse(Buffer.concat(chunks).toString("utf8")) : {});
      } catch (_) {
        reject(new Error("Invalid JSON"));
      }
    });
    req.on("error", reject);
  });
}

function sendJson(res, status, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "no-store",
  });
  res.end(body);
}

function parseCookies(header = "") {
  const out = {};
  for (const part of header.split(";")) {
    const index = part.indexOf("=");
    if (index > 0) out[part.slice(0, index).trim()] = decodeURIComponent(part.slice(index + 1).trim());
  }
  return out;
}

function safeEqual(a, b) {
  const left = Buffer.from(String(a || ""));
  const right = Buffer.from(String(b || ""));
  return left.length === right.length && crypto.timingSafeEqual(left, right);
}

async function pickPort(preferred) {
  for (let port = preferred; port < preferred + 20; port += 1) {
    if (await isPortFree(port)) return port;
  }
  throw new Error("No free port for the setup console");
}

function openBrowser(url) {
  if (IS_WIN) {
    runCommand("cmd.exe", ["/c", "start", "", url]).catch(() => {});
  } else if (process.env.DISPLAY) {
    runCommand("xdg-open", [url]).catch(() => {});
  }
}

/** Single running job (install/uninstall) with a replayable event log for SSE clients. */
function createJobHub() {
  let job = null;
  const clients = new Set();
  return {
    get current() { return job; },
    start(kind, runner) {
      if (job && job.state === "running") throw new Error("عملية أخرى قيد التنفيذ");
      job = { id: crypto.randomUUID(), kind, state: "running", events: [] };
      const current = job;
      const emit = (event) => {
        const stamped = { ...event, at: Date.now() };
        current.events.push(stamped);
        if (current.events.length > 5000) current.events.splice(0, 1000);
        for (const res of clients) res.write(`data: ${JSON.stringify(stamped)}\n\n`);
        if (event.type === "log") process.stdout.write(`  ${event.message}\n`);
        if (event.type === "step") process.stdout.write(`[${event.state}] ${event.id}${event.message ? `: ${event.message}` : ""}\n`);
      };
      runner(emit)
        .then(() => { current.state = "done"; })
        .catch((error) => {
          current.state = "failed";
          emit({ type: "error", message: error.message });
        });
      return job;
    },
    subscribe(res) {
      clients.add(res);
      for (const event of job?.events || []) res.write(`data: ${JSON.stringify(event)}\n\n`);
      res.on("close", () => clients.delete(res));
    },
  };
}

let backupRunning = false;

// Runs "<server> --backup --config <file>" in a child process so a long backup
// never blocks the console, and reuses the exact code path the API server uses.
async function runBackupProcess(configPath) {
  // Inside a pkg binary, spawning process.execPath runs it in "node" mode
  // (PKG_EXECPATH is inherited), so the entry script must be passed too.
  const args = [process.argv[1], "--backup", "--config", configPath];
  const result = await runCommand(process.execPath, args, {
    timeoutMs: 60 * 60 * 1000,
    env: { ISMART_CONFIG_PATH: configPath },
  });
  const tail = `${result.stdout}\n${result.stderr}`.trim().split(/\r?\n/).slice(-6).join("\n");
  if (result.code !== 0) throw new Error(`فشل إنشاء النسخة الاحتياطية:\n${tail}`);
  const created = /Backup created:\s*(\S+)/.exec(result.stdout);
  return created ? `تم إنشاء النسخة: ${created[1]}` : tail;
}

async function startSetupServer({ open = true } = {}) {
  const token = crypto.randomBytes(18).toString("base64url");
  const bindHost = IS_WIN ? "127.0.0.1" : "0.0.0.0";
  const port = await pickPort(Number(process.env.ISMART_SETUP_PORT) || paths.SETUP_PORT);
  const jobs = createJobHub();
  const html = fs.readFileSync(path.join(__dirname, "ui", "wizard.html"), "utf8");
  const pkgVersion = (() => {
    try { return require("../../package.json").version; } catch (_) { return "dev"; }
  })();

  const isAuthorized = (req, url) => {
    const cookies = parseCookies(req.headers.cookie);
    return safeEqual(cookies.ismart_setup, token) || safeEqual(url.searchParams.get("token"), token);
  };

  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url, "http://setup.local");
    res.setHeader("X-Frame-Options", "DENY");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader("Referrer-Policy", "no-referrer");

    if (!isAuthorized(req, url)) {
      if (url.pathname.startsWith("/api/")) return sendJson(res, 401, { message: "unauthorized" });
      res.writeHead(401, { "Content-Type": "text/html; charset=utf-8" });
      res.end('<meta charset="utf-8"><body style="font-family:sans-serif;direction:rtl;padding:40px">' +
        "<h2>iSmart Server Setup</h2><p>افتح الرابط الكامل (اللي فيه token) المطبوع في شاشة التثبيت.</p></body>");
      return;
    }

    try {
      if (req.method === "GET" && url.pathname === "/") {
        if (url.searchParams.has("token")) {
          // Swap the token in the URL for a cookie, then drop it from the address bar.
          res.writeHead(302, {
            "Set-Cookie": `ismart_setup=${token}; HttpOnly; SameSite=Strict; Path=/`,
            Location: "/",
          });
          return res.end();
        }
        res.writeHead(200, {
          "Content-Type": "text/html; charset=utf-8",
          "Cache-Control": "no-store",
          "Content-Security-Policy": "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'; connect-src 'self'",
        });
        return res.end(html);
      }

      // Mutating endpoints must come from our own page (CSRF guard).
      if (req.method === "POST") {
        const origin = req.headers.origin;
        if (origin && new URL(origin).host !== req.headers.host) {
          return sendJson(res, 403, { message: "forbidden origin" });
        }
      }

      if (req.method === "GET" && url.pathname === "/api/state") {
        const status = await engine.status();
        const existing = status.configPath ? paths.readConfig(status.configPath) : null;
        return sendJson(res, 200, {
          version: pkgVersion,
          platform: process.platform,
          arch: process.arch,
          elevated: isElevated(),
          packaged: Boolean(process.pkg),
          defaults: paths.defaults(),
          ips: localIPv4Addresses(),
          avx: deps.cpuSupportsAvx(),
          distro: process.platform === "linux" ? deps.linuxDistro().pretty : null,
          adminWebAvailable: Boolean(paths.findAdminWebDir()),
          steps: engine.STEPS,
          status,
          existing: existing
            ? {
                port: existing.PORT,
                mongoUri: paths.sanitizeConfig(existing).MONGODB_URI,
                redis: Boolean(existing.REDIS_URL),
                installDir: existing.ISMART_INSTALL_DIR,
                dataDir: existing.UPLOADS_DIR ? path.dirname(existing.UPLOADS_DIR) : null,
                publicHost: existing.BASE_URL ? new URL(existing.BASE_URL).hostname : null,
              }
            : null,
          job: jobs.current ? { id: jobs.current.id, kind: jobs.current.kind, state: jobs.current.state } : null,
        });
      }

      if (req.method === "POST" && url.pathname === "/api/test-mongo") {
        const body = await readBody(req);
        return sendJson(res, 200, await deps.testMongoUri(String(body.uri || ""), 6000));
      }

      if (req.method === "POST" && url.pathname === "/api/install") {
        const body = await readBody(req);
        const previous = paths.findExistingConfigPath();
        const options = engine.normalizeOptions(body);
        // Reconfiguring an existing install keeps the stored Mongo URI unless a new one is typed.
        if (previous && !body.mongoUri) {
          options.mongoUri = paths.readConfig(previous)?.MONGODB_URI || options.mongoUri;
        }
        const errors = engine.validateOptions(options, { requireAdmin: !previous });
        if (errors.length) return sendJson(res, 400, { message: errors.join("\n") });
        const job = jobs.start("install", (emit) => engine.install(options, emit));
        return sendJson(res, 202, { jobId: job.id });
      }

      if (req.method === "POST" && url.pathname === "/api/uninstall") {
        const body = await readBody(req);
        const job = jobs.start("uninstall", (emit) => engine.uninstall({ removeData: body.removeData === true }, emit));
        return sendJson(res, 202, { jobId: job.id });
      }

      if (req.method === "GET" && url.pathname === "/api/events") {
        res.writeHead(200, {
          "Content-Type": "text/event-stream",
          "Cache-Control": "no-store",
          Connection: "keep-alive",
        });
        res.write(": connected\n\n");
        jobs.subscribe(res);
        return;
      }

      const control = url.pathname.match(/^\/api\/service\/(start|stop|restart)$/);
      if (req.method === "POST" && control) {
        const config = paths.readConfig(paths.findExistingConfigPath() || "");
        await service.controlService(control[1], config?.ISMART_INSTALL_DIR || paths.defaults().installDir);
        return sendJson(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/api/backup") {
        const configPath = paths.findExistingConfigPath();
        if (!configPath) return sendJson(res, 409, { message: "السيرفر غير مثبت بعد." });
        if (backupRunning) return sendJson(res, 409, { message: "فيه نسخة احتياطية شغالة بالفعل." });
        backupRunning = true;
        try {
          const output = await runBackupProcess(configPath);
          return sendJson(res, 200, { ok: true, output });
        } finally {
          backupRunning = false;
        }
      }

      if (req.method === "GET" && url.pathname === "/api/logs") {
        const config = paths.readConfig(paths.findExistingConfigPath() || "");
        const dataDir = config?.UPLOADS_DIR ? path.dirname(config.UPLOADS_DIR) : paths.defaults().dataDir;
        return sendJson(res, 200, { text: await service.readServiceLogs(dataDir, 300) });
      }

      if (req.method === "POST" && url.pathname === "/api/exit") {
        sendJson(res, 200, { ok: true });
        setTimeout(() => process.exit(0), 300);
        return;
      }

      sendJson(res, 404, { message: "not found" });
    } catch (error) {
      sendJson(res, 500, { message: error.message });
    }
  });

  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, bindHost, resolve);
  });

  const hosts = IS_WIN ? ["localhost"] : ["localhost", ...localIPv4Addresses()];
  const urls = hosts.map((host) => `http://${host}:${port}/?token=${token}`);
  const line = "═".repeat(66);
  process.stdout.write(`\n${line}\n  iSmart Server — Setup & Management Console\n${line}\n`);
  process.stdout.write("  افتح الرابط ده في المتصفح لإكمال التثبيت / إدارة السيرفر:\n\n");
  for (const u of urls) process.stdout.write(`    ${u}\n`);
  process.stdout.write(`\n  اترك هذه النافذة مفتوحة أثناء التثبيت.  (Ctrl+C للإغلاق)\n${line}\n\n`);
  if (open) openBrowser(urls[0]);
  return { server, port, token, urls };
}

module.exports = { startSetupServer };
