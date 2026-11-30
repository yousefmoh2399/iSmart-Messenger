const path = require("path");

const imageExtensions = new Set([
  ".png",
  ".jpg",
  ".jpeg",
  ".webp",
  ".gif",
  ".bmp",
]);

const audioExtensions = new Set([
  ".aac",
  ".m4a",
  ".mp3",
  ".wav",
  ".ogg",
  ".webm",
  ".opus",
]);

function sanitizeMetadataValue(value, maxLength = 255) {
  return String(value || "").trim().slice(0, maxLength);
}

function attachmentBaseName(value) {
  const name = path.win32.basename(String(value || "").trim()).trim();
  return name === "." || name === ".." ? "" : name;
}

function sanitizeAttachmentFileName(value, fallback) {
  const fallbackName = sanitizeMetadataValue(attachmentBaseName(fallback), 255);
  let fileName = sanitizeMetadataValue(attachmentBaseName(value), 255);
  if (!fileName) {
    return fallbackName || null;
  }

  fileName = fileName.replace(/[\\/:*?"<>|]/g, "_").trim();
  if (!fileName) {
    return fallbackName || null;
  }

  const fallbackExt = path.extname(fallbackName);
  const customExt = path.extname(fileName);
  if (!customExt && fallbackExt) {
    fileName = `${fileName}${fallbackExt}`;
  }

  return fileName.slice(0, 255);
}

function attachmentContentType(message) {
  const type = String(message.mimeType || "").trim();
  if (message.messageType === "pdf" ||
      path.extname(message.storedFilePath || "").toLowerCase() === ".pdf") {
    return "application/pdf";
  }
  return type || "application/octet-stream";
}

function classifyAttachment(file) {
  if (!file) {
    return { messageType: "text", fileUrl: null, fileName: null, fileSize: null, mimeType: null };
  }

  const mimeType = sanitizeMetadataValue(file.mimetype, 120);
  const fileName = sanitizeMetadataValue(attachmentBaseName(file.originalname), 255);
  const extension = path.extname(fileName || file.path || "").toLowerCase();
  let messageType = "file";

  if (mimeType.startsWith("image/") || imageExtensions.has(extension)) {
    messageType = "image";
  } else if (mimeType === "application/pdf" || extension === ".pdf") {
    messageType = "pdf";
  } else if (mimeType.startsWith("audio/") || audioExtensions.has(extension)) {
    messageType = "audio";
  }

  return {
    messageType,
    fileUrl: `/api/chat/messages/${file.conversationId}/${path.basename(file.path)}/file`,
    fileName,
    fileSize: Number(file.size || 0),
    mimeType,
  };
}

module.exports = {
  attachmentBaseName,
  attachmentContentType,
  classifyAttachment,
  sanitizeAttachmentFileName,
};
