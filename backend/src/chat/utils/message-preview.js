"use strict";

const { attachmentBaseName } = require("../services/chat-attachment.service");

const IMAGE_EXT = /\.(jpe?g|png|webp|gif|heic|heif)$/i;
const AUDIO_EXT = /\.(m4a|aac|mp3|wav|ogg|opus)$/i;
const VIDEO_EXT = /\.(mp4|mov|m4v|webm|3gp)$/i;

function formatVoiceDuration(ms) {
  const totalSeconds = Math.round(Number(ms) / 1000);
  if (!Number.isFinite(totalSeconds) || totalSeconds <= 0) return "";
  const minutes = Math.floor(totalSeconds / 60);
  const seconds = String(totalSeconds % 60).padStart(2, "0");
  return `${minutes}:${seconds}`;
}

/** What kind of attachment a message carries, from its type, metadata and name. */
function attachmentKind(message) {
  const type = String(message?.messageType || "").toLowerCase();
  const meta = message?.metadata || {};
  const name = String(message?.fileName || "");
  const mime = String(message?.mimeType || "").toLowerCase();
  if (meta.voiceNote === true || type === "audio" || mime.startsWith("audio/") || AUDIO_EXT.test(name)) {
    return "voice";
  }
  if (meta.sticker === true || meta.isSticker === true) return "sticker";
  if (type === "gif") return "gif";
  if (type === "image" || mime.startsWith("image/") || IMAGE_EXT.test(name)) return "photo";
  if (mime.startsWith("video/") || VIDEO_EXT.test(name)) return "video";
  if (type === "pdf" || /\.pdf$/i.test(name)) return "pdf";
  if (type === "file" || name) return "file";
  return null;
}

/**
 * The short label a messenger shows for an attachment in the chat list and in
 * notifications, e.g. "🎤 رسالة صوتية (0:12)" or "📷 صورة", instead of the
 * raw file name ("voice_1733.m4a").
 */
function attachmentPreviewLabel(message) {
  const kind = attachmentKind(message);
  const name = attachmentBaseName(message?.fileName) || "";
  switch (kind) {
    case "voice": {
      const duration = formatVoiceDuration(message?.metadata?.durationMs);
      return duration ? `🎤 رسالة صوتية (${duration})` : "🎤 رسالة صوتية";
    }
    case "sticker":
      return "🖼 ملصق";
    case "gif":
      return "🎞 GIF";
    case "photo":
      return "📷 صورة";
    case "video":
      return "🎬 فيديو";
    case "pdf":
      return name ? `📄 ${name}` : "📄 ملف PDF";
    case "file":
      return name ? `📎 ${name}` : "📎 ملف";
    default:
      return "";
  }
}

/** Preview text for a message: its text, with a kind icon for media captions. */
function messagePreviewText(message) {
  const content = String(message?.content || "").replace(/[\r\n]+/g, " ").trim();
  const label = attachmentPreviewLabel(message);
  if (!content) return label;
  const kind = attachmentKind(message);
  if (kind === "photo") return `📷 ${content}`;
  if (kind === "video") return `🎬 ${content}`;
  return content;
}

module.exports = {
  attachmentKind,
  attachmentPreviewLabel,
  formatVoiceDuration,
  messagePreviewText,
};
