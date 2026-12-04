const path = require("path");
const fs = require("fs").promises;

const { resolveStoredUploadPath } = require("./storage-paths");

const unreachableCodes = new Set(["EHOSTUNREACH", "ENETUNREACH", "ENETDOWN"]);

async function sendUploadFile(
  res,
  storedPath,
  {
    contentType,
    disposition,
    fileName,
    cacheControl,
    notFoundMessage = "File not found.",
    logLabel = "upload-file",
  } = {},
) {
  const resolvedPath = resolveStoredUploadPath(storedPath);
  if (!resolvedPath) {
    console.warn(`[${logLabel}] Missing file`, {
      storedPath,
      resolvedPath,
    });
    res.status(404).json({ message: notFoundMessage });
    return;
  }

  try {
    const stat = await fs.stat(resolvedPath, { bigint: true });
    if (!stat.isFile()) {
      res.status(404).json({ message: notFoundMessage });
      return;
    }
    res.setHeader("ETag", ['"', stat.ino.toString(16), "-", stat.size.toString(16),
      "-", stat.mtimeNs.toString(16), "-", stat.ctimeNs.toString(16), '"'].join(""));
  } catch (error) {
    if (["ENOENT", "ENOTDIR"].includes(error.code)) {
      res.status(404).json({ message: notFoundMessage });
    } else {
      console.warn(`[${logLabel}] upload storage unavailable`, {
        resolvedPath,
        code: error.code,
        syscall: error.syscall ?? null,
      });
      const status = unreachableCodes.has(error.code) ? 503 : 500;
      res.status(status).json({ message: "File storage is temporarily unavailable." });
    }
    return;
  }

  if (cacheControl) {
    res.setHeader("Cache-Control", cacheControl);
  }

  res.setHeader("Access-Control-Allow-Origin", "*");
  res.setHeader("Cross-Origin-Resource-Policy", "cross-origin");
  res.setHeader("Timing-Allow-Origin", "*");

  // Allow long-running downloads over slow branch VPNs
  try {
    const req = res.req;
    if (req && req.socket) {
      req.socket.setTimeout(30 * 60 * 1000);
    }
    res.setTimeout(30 * 60 * 1000);
  } catch (_) {}

  res.setHeader("Accept-Ranges", "bytes");
  res.setHeader("x-no-compression", "1");

  const resolvedContentType = contentType || inferContentType(resolvedPath);
  if (resolvedContentType) {
    res.setHeader("Content-Type", resolvedContentType);
  }
  if (disposition) {
    let resolvedFileName = String(fileName || path.basename(resolvedPath)).trim() || "file";
    if (resolvedContentType?.split(";")[0].trim().toLowerCase() === "application/pdf" &&
        !resolvedFileName.toLowerCase().endsWith(".pdf")) {
      resolvedFileName = resolvedFileName.replace(/[. ]+$/, "") + ".pdf";
    }
    res.setHeader(
      "Content-Disposition",
      `${disposition}; filename="${encodeURIComponent(resolvedFileName)}"`,
    );
  }

  res.sendFile(resolvedPath, (error) => {
    if (!error) {
      return;
    }

    const isClientAbort =
      ["ECONNABORTED", "EPIPE", "ECONNRESET", "ECANCELED", "ETIMEDOUT"].includes(error.code) ||
      error.message === "Request aborted" ||
      error.status === 416;

    const networkFailure = unreachableCodes.has(error.code);
    const disconnected = Boolean(res.req?.aborted || res.socket?.destroyed || res.destroyed);
    // A broken client connection can surface as EHOSTUNREACH/ENETUNREACH from
    // res.sendFile. It is an expected disconnect (especially on flaky branch
    // links), so keep it out of PM2 error logs. A network error before the
    // response socket is known to be gone remains actionable and is logged.
    const expectedNetworkDisconnect = networkFailure && disconnected;
    if (!isClientAbort && !expectedNetworkDisconnect) {
      console.warn(`[${logLabel}] ${networkFailure ? "network unreachable while serving file" : "sendFile failed"}`, {
        storedPath,
        resolvedPath,
        code: error.code,
        syscall: error.syscall ?? null,
        headersSent: res.headersSent,
        clientDisconnected: disconnected,
        source: error.path ? "storage" : disconnected ? "connection" : "unknown",
        message: error.message,
      });
    }

    if (res.destroyed || res.writableEnded || res.socket?.destroyed || res.headersSent) {
      return;
    }

    if (error.code === "ENOENT") {
      res.status(404).json({ message: notFoundMessage });
      return;
    }

    if (error.status === 416 || error.statusCode === 416) {
      res.status(416).json({ message: "Range Not Satisfiable" });
      return;
    }

    if (networkFailure) {
      res.status(503).json({ message: "File transfer temporarily unavailable." });
      return;
    }
    res.status(500).json({ message: "Failed to read file." });
  });
}

module.exports = {
  sendUploadFile,
};

function inferContentType(filePath) {
  switch (path.extname(filePath || "").toLowerCase()) {
    case ".png":
      return "image/png";
    case ".jpg":
    case ".jpeg":
      return "image/jpeg";
    case ".webp":
      return "image/webp";
    case ".gif":
      return "image/gif";
    case ".bmp":
      return "image/bmp";
    case ".pdf":
      return "application/pdf";
    case ".mp3":
      return "audio/mpeg";
    case ".wav":
      return "audio/wav";
    case ".ogg":
      return "audio/ogg";
    case ".webm":
      return "audio/webm";
    default:
      return null;
  }
}
