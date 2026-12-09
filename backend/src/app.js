const { TextEncoder, TextDecoder } = require("text-encoding");
const util = require("util");
global.TextEncoder = TextEncoder;
global.TextDecoder = TextDecoder;
util.TextEncoder = TextEncoder;
util.TextDecoder = TextDecoder;

const path = require("path");
const express = require("express");
const compression = require("compression");
const cors = require("cors");
const helmet = require("helmet");
const morgan = require("morgan");
const rateLimit = require("express-rate-limit");
const {
  allowDetailedHealth,
  allowUnsafeCors,
  corsOrigin,
  env,
  trustProxy,
} = require("./config/env");
const { getDatabaseStatus } = require("./config/database");
const { getRedisStatus } = require("./config/redis");
const { requestTelemetryMiddleware } = require("./middleware/request-telemetry.middleware");
const authRoutes = require("./routes/auth.routes");
const documentRoutes = require("./routes/document.routes");
const userRoutes = require("./routes/user.routes");
const adminBackupRoutes = require("./admin/backup/backup.routes");
const adminUpdateRoutes = require("./admin/updates/update-admin.routes");
const updateClientRoutes = require("./admin/updates/update-client.routes");
const announcementRoutes = require("./admin/announcements/announcement.routes");
const adminAppSettingsRoutes = require("./admin/app-settings/app-settings.routes");
const appSettingsRoutes = require("./routes/app-settings.routes");
const departmentRoutes = require("./chat/routes/department.routes");
const adminDepartmentRoutes = require("./chat/routes/admin-department.routes");
const branchRoutes = require("./chat/routes/branch.routes");
const adminBranchRoutes = require("./chat/routes/admin-branch.routes");
const adminRoleRoutes = require("./chat/routes/admin-role.routes");
const chatRoutes = require("./chat/routes/chat.routes");
const ticketRoutes = require("./tickets/routes/ticket.routes");
const printerRoutes = require("./printers/routes/printer.routes");
const purchasingRoutes = require("./purchasing/routes/purchasing.routes");
const {
  notFoundHandler,
  errorHandler,
} = require("./middleware/error.middleware");

const app = express();

// Flutter web needs wasm/eval, blob workers and inline bootstrap scripts.
const ADMIN_WEB_CSP = [
  "default-src 'self'",
  "script-src 'self' 'unsafe-inline' 'unsafe-eval' 'wasm-unsafe-eval' blob:",
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data: blob: http: https:",
  "font-src 'self' data:",
  "connect-src 'self' ws: wss: http: https: data: blob:",
  "worker-src 'self' blob:",
  "media-src 'self' data: blob: http: https:",
  "frame-ancestors 'self'",
].join("; ");

/**
 * Serves the admin panel (the desktop app's Flutter web build) at /admin/,
 * so the server can be fully managed from any browser on the network.
 */
function mountAdminWeb(expressApp) {
  const { findAdminWebDir } = require("./setup/paths");
  const fs = require("fs");
  const dir = findAdminWebDir();
  if (!dir) return;
  let indexHtml = null;
  const loadIndex = () => {
    if (indexHtml === null || env !== "production") {
      indexHtml = fs
        .readFileSync(path.join(dir, "index.html"), "utf8")
        .replace(/<base href="[^"]*"\s*\/?>/i, '<base href="/admin/">');
    }
    return indexHtml;
  };
  const sendIndex = (req, res) => {
    res.set({
      "Content-Security-Policy": ADMIN_WEB_CSP,
      "Cache-Control": "no-cache",
      "Content-Type": "text/html; charset=utf-8",
    });
    res.send(loadIndex());
  };
  expressApp.get("/admin", (req, res, next) => {
    // Express routing ignores the trailing slash, so only redirect the bare path.
    if (req.path.endsWith("/")) return next();
    res.redirect(301, "/admin/");
  });
  expressApp.get(["/admin/", "/admin/index.html"], sendIndex);
  expressApp.use(
    "/admin",
    (req, res, next) => {
      res.set("Content-Security-Policy", ADMIN_WEB_CSP);
      next();
    },
    express.static(dir, {
      index: false,
      fallthrough: true,
      // Revalidate with ETag: tiny 304s instead of re-downloading after an update.
      setHeaders: (res) => res.set("Cache-Control", "no-cache"),
    }),
  );
  // Client-side routes fall back to the app shell.
  expressApp.get(/^\/admin\/(?!assets\/|canvaskit\/).*/, (req, res, next) => {
    if (path.extname(req.path)) return next();
    sendIndex(req, res);
  });
}

app.set("trust proxy", trustProxy);

function buildCorsOrigin() {
  if (corsOrigin === "*") {
    if (env === "production" && !allowUnsafeCors) {
      throw new Error(
        "CORS_ORIGIN=* is not allowed in production. Set CORS_ORIGIN to explicit origins.",
      );
    }
    return true;
  }
  return corsOrigin;
}

function sanitizeMorganUrl(url) {
  try {
    const parsed = new URL(url, "http://local");
    for (const key of ["token", "accessToken", "refreshToken"]) {
      if (parsed.searchParams.has(key)) {
        parsed.searchParams.set(key, "[redacted]");
      }
    }
    return `${parsed.pathname}${parsed.search}${parsed.hash}`;
  } catch (_) {
    return String(url || "").replace(
      /([?&](?:token|accessToken|refreshToken)=)[^&]+/gi,
      "$1[redacted]",
    );
  }
}

morgan.token("safe-url", (req) => sanitizeMorganUrl(req.originalUrl || req.url));

app.use(
  cors({
    origin: buildCorsOrigin(),
  }),
);
app.use(
  compression({
    filter: (req, res) => {
      if (req.headers["x-no-compression"] || res.getHeader("x-no-compression")) {
        return false;
      }
      const reqUrl = String(req.originalUrl || req.url || "").toLowerCase();
      if (
        reqUrl.includes("/download") ||
        reqUrl.includes("/api/updates/releases") ||
        reqUrl.includes("/api/chat/transfers")
      ) {
        return false;
      }
      const contentType = String(res.getHeader("Content-Type") || "").toLowerCase();
      if (
        contentType.includes("octet-stream") ||
        contentType.includes("zip") ||
        contentType.includes("x-msdownload") ||
        contentType.includes("vnd.android.package-archive")
      ) {
        return false;
      }
      return compression.filter(req, res);
    },
  }),
);
app.use(helmet());
app.use(requestTelemetryMiddleware);
app.use(
  morgan(":method :safe-url :status :response-time ms - :res[content-length]", {
    skip: (req) =>
      req.method === "POST" &&
      /^\/api\/updates\/tasks\/[a-f0-9]{24}\/progress$/i.test(
        req.originalUrl || req.url || "",
      ),
  }),
);
app.use(express.json({ limit: "50mb" }));
app.use(express.urlencoded({ extended: true, limit: "50mb" }));

app.use(
  "/api",
  rateLimit({
    windowMs: 60 * 1000,
    max: 3000,
    keyGenerator: (req) => {
      const auth = req.headers.authorization;
      if (auth && typeof auth === "string" && auth.startsWith("Bearer ")) {
        return "user_" + auth.slice(-32);
      }
      return req.ip;
    },
    skip: (req) =>
      req.method === "POST" &&
      /^\/api\/updates\/tasks\/[a-f0-9]{24}\/progress$/i.test(
        req.originalUrl || req.url || "",
      ),
    standardHeaders: true,
    legacyHeaders: false,
    message: {
      success: false,
      message: "تم تجاوز عدد الطلبات المسموح. حاول مرة أخرى بعد قليل.",
    },
  }),
);

// Increase timeout for upload endpoints
app.use("/api/admin/updates/releases", (req, res, next) => {
  req.setTimeout(60 * 60 * 1000); // 60 minutes for large release uploads over VPN
  res.setTimeout(60 * 60 * 1000);
  next();
});
app.use("/api/updates", (req, res, next) => {
  req.setTimeout(60 * 60 * 1000); // 60 minutes for slow branch VPN downloads
  res.setTimeout(60 * 60 * 1000);
  next();
});
app.use("/api/chat/transfers", (req, res, next) => {
  req.setTimeout(30 * 60 * 1000);
  res.setTimeout(30 * 60 * 1000);
  next();
});
app.use("/api/chat/messages", (req, res, next) => {
  req.setTimeout(30 * 60 * 1000);
  res.setTimeout(30 * 60 * 1000);
  next();
});
app.use("/api/documents", (req, res, next) => {
  req.setTimeout(30 * 60 * 1000);
  res.setTimeout(30 * 60 * 1000);
  next();
});

app.get("/", (req, res) => {
  res.status(200).json({
    status: "ok",
    service: "workplace-document-backend",
  });
});

app.get("/privacy-policy", (req, res) => {
  res.sendFile(path.join(__dirname, "assets", "privacy-policy.html"));
});

app.get("/health", (req, res) => {
  const payload = {
    status: "ok",
    service: "workplace-document-backend",
    loginReady: getDatabaseStatus() === "connected",
  };
  if (allowDetailedHealth) {
    payload.database = getDatabaseStatus();
    payload.redis = getRedisStatus();
  }
  res.set("Cache-Control", "no-store").status(200).json(payload);
});

mountAdminWeb(app);

app.use("/api/auth", authRoutes);
app.use("/api/documents", documentRoutes);
app.use("/api/users", userRoutes);
app.use("/api/admin/users", userRoutes);

// Increase timeout for admin backup operations
app.use("/api/admin/backup", (req, res, next) => {
  req.setTimeout(15 * 60 * 1000); // 15 minutes
  res.setTimeout(15 * 60 * 1000);
  next();
});
app.use("/api/admin/backup", adminBackupRoutes);
app.use("/api/admin/ops", require("./admin/ops/ops.routes"));

app.use("/api/admin/updates", adminUpdateRoutes);
app.use("/api/admin/app-settings", adminAppSettingsRoutes);
app.use("/api/admin/system-monitor", require("./admin/system-monitor/system-monitor.routes"));
app.use("/api/updates", updateClientRoutes);
app.use("/api/announcements", announcementRoutes);
app.use("/api/app-settings", appSettingsRoutes);
app.use("/api/client-errors", require("./routes/client-error.routes"));
app.use("/api/departments", departmentRoutes);
app.use("/api/admin/departments", adminDepartmentRoutes);
app.use("/api/branches", branchRoutes);
app.use("/api/admin/branches", adminBranchRoutes);
app.use("/api/admin/roles", adminRoleRoutes);
app.use("/api/chat", chatRoutes);


app.use("/api/tickets", ticketRoutes);
app.use("/api/admin/tickets", ticketRoutes);
app.use("/api/printers", printerRoutes);
app.use("/api/admin/printers", printerRoutes);
app.use("/api/purchase-requests", purchasingRoutes);
app.use("/api/report-templates", require("./reports/routes/report-template.routes"));
app.use("/api/admin/report-templates", require("./reports/routes/report-template.routes"));

app.use(notFoundHandler);
app.use(errorHandler);

module.exports = app;
