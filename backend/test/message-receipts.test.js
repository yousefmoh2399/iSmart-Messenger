const test = require("node:test");
const assert = require("node:assert/strict");

const {
  getMessageReadReceipts,
  serializeMessage,
  buildLastMessagePayload,
} = require("../src/chat/services/chat.service");

test("chat attachment names use the basename on upload and for existing messages", () => {
  const {
    classifyAttachment,
    sanitizeAttachmentFileName,
  } = require("../src/chat/services/chat-attachment.service");
  const originalName = String.raw`C:\Users\sender\Documents\تقرير المبيعات.PDF`;
  const attachment = classifyAttachment({
    conversationId: "chat",
    originalname: originalName,
    path: "uploads/stored.pdf",
    mimetype: "application/octet-stream",
    size: 42,
  });

  assert.equal(attachment.fileName, "تقرير المبيعات.PDF");
  assert.equal(attachment.messageType, "pdf");
  assert.equal(attachment.fileUrl, "/api/chat/messages/chat/stored.pdf/file");
  assert.equal(sanitizeAttachmentFileName(String.raw`\\branch\share\تقرير آخر`, originalName), "تقرير آخر.PDF");
  assert.equal(sanitizeAttachmentFileName(undefined, originalName), "تقرير المبيعات.PDF");
  assert.equal(sanitizeAttachmentFileName("اسم مخصص (2).pdf", originalName), "اسم مخصص (2).pdf");

  const legacyMessage = {
    _id: "message",
    conversationId: "chat",
    senderId: "sender",
    messageType: "pdf",
    fileUrl: attachment.fileUrl,
    storedFilePath: "uploads/stored.pdf",
    fileName: originalName,
    content: "",
  };
  assert.equal(serializeMessage(legacyMessage).fileName, "تقرير المبيعات.PDF");
  assert.equal(serializeMessage(legacyMessage).fileUrl, attachment.fileUrl);
  assert.equal(buildLastMessagePayload(legacyMessage).content, "📄 تقرير المبيعات.PDF");
  assert.equal(buildLastMessagePayload({ ...legacyMessage, content: "للمراجعة" }).content, "للمراجعة");
});

test("serializeMessage excludes the sender from seenBy and deliveredTo", () => {
  const senderId = "66f000000000000000000001";
  const recipientId = "66f000000000000000000002";

  const message = {
    _id: "66f000000000000000000010",
    conversationId: "66f000000000000000000099",
    senderId,
    content: "مرحبا",
    messageType: "text",
    createdAt: new Date(),
    updatedAt: new Date(),
    seenBy: [
      { userId: senderId, at: new Date() },
      { userId: recipientId, at: new Date() },
    ],
    deliveredTo: [
      { userId: senderId, at: new Date() },
      { userId: recipientId, at: new Date() },
    ],
  };

  const serialized = serializeMessage(message);

  assert.equal(serialized.seenBy.length, 1);
  assert.equal(serialized.seenBy[0].userId, recipientId);

  assert.equal(serialized.deliveredTo.length, 1);
  assert.equal(serialized.deliveredTo[0].userId, recipientId);
});

test("buildLastMessagePayload formats lastMessage with correct status and filtered receipts", () => {
  const senderId = "66f000000000000000000001";
  const recipientId = "66f000000000000000000002";

  const message = {
    _id: "66f000000000000000000010",
    conversationId: "66f000000000000000000099",
    content: "السلام عليكم",
    senderId,
    senderName: "أحمد",
    messageType: "text",
    seenBy: [
      { userId: senderId, at: new Date() },
      { userId: recipientId, at: new Date() },
    ],
    deliveredTo: [
      { userId: senderId, at: new Date() },
      { userId: recipientId, at: new Date() },
    ],
    createdAt: new Date(),
  };

  const payload = buildLastMessagePayload(message);
  assert.ok(payload);
  assert.equal(payload.content, "السلام عليكم");
  assert.equal(payload.status, "read");
  assert.equal(payload.seenBy.length, 1);
  assert.equal(payload.seenBy[0].userId, recipientId);
  assert.equal(payload.deliveredTo.length, 1);
  assert.equal(payload.deliveredTo[0].userId, recipientId);
});

test("nudge claims an unread direct message once before notifying only the other member", async (t) => {
  const { nudgeChatMessage } = require("../src/chat/controllers/chat.controller");
  const Message = require("../src/chat/models/message.model");
  const Conversation = require("../src/chat/models/conversation.model");
  const sender = "66f000000000000000000001";
  const recipient = "66f000000000000000000002";
  const conversationId = "66f000000000000000000003";
  const messageId = "66f000000000000000000004";
  t.mock.method(Message, "findOne", (filter) => {
    assert.equal(filter.senderId, sender);
    assert.equal(filter.isDeleted, false);
    return { select: () => ({ lean: async () => ({ _id: messageId, conversationId }) }) };
  });
  const conversation = { _id: conversationId, type: "direct", members: [{ _id: sender }, { _id: recipient }] };
  t.mock.method(Conversation, "findOne", () => ({
    populate() { return this; }, exec: async () => conversation,
  }));
  let claimed = false;
  t.mock.method(Message, "updateOne", async (filter, update) => {
    assert.equal(filter._id, messageId);
    assert.equal(filter["seenBy.userId"].$ne, recipient);
    assert.equal(update.$set.lastNudgedAt - filter.$or[1].lastNudgedAt.$lte, 300000);
    if (claimed) return { modifiedCount: 0 };
    claimed = true;
    return { modifiedCount: 1 };
  });
  const MemberState = require("../src/chat/models/conversation-member-state.model");
  const PushDevice = require("../src/models/push-device.model");
  t.mock.method(MemberState, "find", () => ({ lean: async () => [] }));
  t.mock.method(PushDevice, "find", () => ({ lean: async () => [] }));
  const events = [];
  const io = { to: (room) => ({ emit: (event, data) => events.push({ room, event, data }) }) };
  const req = { user: { id: sender, role: "admin" }, params: { id: messageId }, app: { get: () => io } };
  const res = { sendStatus: (code) => assert.equal(code, 204) };
  await nudgeChatMessage(req, res, (error) => { throw error; });
  await nudgeChatMessage(req, res, (error) => assert.equal(error.statusCode, 409));
  conversation.type = "group";
  await nudgeChatMessage(req, res, (error) => assert.equal(error.statusCode, 400));
  assert.equal(events.length, 1);
  assert.equal(events[0].room, "user:" + recipient);
  assert.equal(events[0].event, "message_nudge");
  assert.equal(events[0].data.messageId, messageId);
});

test("receipts honour broadcast audience and the member's visible history", async (t) => {
  const Message = require("../src/chat/models/message.model");
  const Conversation = require("../src/chat/models/conversation.model");
  const MemberState = require("../src/chat/models/conversation-member-state.model");
  const conversationId = "66f000000000000000000099";
  const senderId = "66f000000000000000000001";
  const recipientId = "66f000000000000000000002";
  const messageId = "66f000000000000000000010";
  const sender = { _id: senderId, username: "sender" };
  const recipient = { _id: recipientId, username: "recipient" };
  const sentAt = new Date("2026-10-04T12:00:00Z");
  const currentUser = { id: recipientId, role: "user" };
  const message = {
    _id: messageId,
    conversationId,
    senderId,
    createdAt: sentAt,
    seenBy: [],
    deliveredTo: [],
  };
  let memberState = null;
  t.mock.method(Message, "findById", () => ({
    populate() { return this; },
    exec: async () => message,
  }));
  t.mock.method(Conversation, "findOne", () => ({
    populate() { return this; },
    exec: async () => ({
      _id: conversationId,
      type: "broadcast",
      createdBy: senderId,
      members: [sender, recipient],
    }),
  }));
  t.mock.method(MemberState, "findOne", () => ({ lean: async () => memberState }));

  await assert.rejects(getMessageReadReceipts(currentUser, messageId), { statusCode: 404 });
  message.deliveredTo = [{ userId: recipient, at: sentAt }];
  const receipts = await getMessageReadReceipts(currentUser, messageId);
  assert.equal(receipts.deliveredTo[0]._id, recipientId);
  memberState = { membershipStatus: "active", clearHistoryAt: sentAt };
  await assert.rejects(getMessageReadReceipts(currentUser, messageId), { statusCode: 404 });
});
