const test = require("node:test");
const assert = require("node:assert/strict");
const { attachmentPreviewLabel, messagePreviewText } = require("../src/chat/utils/message-preview");

test("voice notes and photos get messenger labels, not file names", () => {
  assert.equal(
    attachmentPreviewLabel({ messageType: "audio", fileName: "voice_1733.m4a", metadata: { voiceNote: true, durationMs: 12400 } }),
    "🎤 رسالة صوتية (0:12)",
  );
  assert.equal(attachmentPreviewLabel({ messageType: "file", fileName: "rec.m4a" }), "🎤 رسالة صوتية");
  assert.equal(attachmentPreviewLabel({ messageType: "image", fileName: "IMG_0042.jpg" }), "📷 صورة");
  assert.equal(attachmentPreviewLabel({ messageType: "image", fileName: "s.png", metadata: { sticker: true } }), "🖼 ملصق");
  assert.equal(attachmentPreviewLabel({ messageType: "pdf", fileName: "report.pdf" }), "📄 report.pdf");
  assert.equal(attachmentPreviewLabel({ messageType: "file", fileName: "sheet.xlsx" }), "📎 sheet.xlsx");
  assert.equal(attachmentPreviewLabel({ messageType: "text" }), "");
});

test("captions keep their text, with the photo icon in front", () => {
  assert.equal(messagePreviewText({ messageType: "image", fileName: "a.jpg", content: "الفاتورة" }), "📷 الفاتورة");
  assert.equal(messagePreviewText({ messageType: "text", content: "أهلاً\nبيك" }), "أهلاً بيك");
  assert.equal(messagePreviewText({ messageType: "audio", fileName: "v.m4a", metadata: { durationMs: 65000 } }), "🎤 رسالة صوتية (1:05)");
});
