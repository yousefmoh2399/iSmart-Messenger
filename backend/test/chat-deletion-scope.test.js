const { test } = require("node:test");
const assert = require("node:assert/strict");
const Conversation = require("../src/chat/models/conversation.model");
const Message = require("../src/chat/models/message.model");
const MemberState = require("../src/chat/models/conversation-member-state.model");
const AuditLog = require("../src/chat/models/audit-log.model");
const {
  deleteConversation, deleteMessage, listMessagesForConversation,
} = require("../src/chat/services/chat.service");

const sender = { id: "650000000000000000000001", role: "admin" };
const recipient = { id: "650000000000000000000002", role: "admin" };
const conversation = {
  _id: "650000000000000000000010",
  type: "direct",
  members: [sender.id, recipient.id],
};
const messageId = "650000000000000000000100";

function mockConversation(t) {
  t.mock.method(Conversation, "findOne", () => {
    const query = {
      populate: () => query,
      exec: async () => conversation,
      lean: async () => conversation,
    };
    return query;
  });
}

test("personal message removal hides it only for the recipient, including after reload", async (t) => {
  mockConversation(t);
  const message = {
    _id: messageId,
    conversationId: conversation._id,
    senderId: sender.id,
    content: "Original message",
    storedFilePath: "/original-attachment.pdf",
    hiddenFor: [],
  };
  t.mock.method(Message, "findById", () => ({ exec: async () => message }));
  const hide = t.mock.method(Message, "updateOne", async (_filter, update) => {
    message.hiddenFor.push(update.$addToSet.hiddenFor);
  });
  const updateConversation = t.mock.method(Conversation, "updateOne", async () => {});
  t.mock.method(MemberState, "findOne", () => ({ lean: async () => null }));
  t.mock.method(Message, "find", (filter) => {
    const query = {
      sort: () => query,
      limit: () => query,
      populate: () => query,
      exec: async () => message.hiddenFor.includes(filter.hiddenFor?.$ne) ? [] : [message],
    };
    return query;
  });

  await assert.rejects(
    deleteMessage(recipient, messageId, { scope: "global" }),
    { statusCode: 403 },
  );
  assert.equal(hide.mock.callCount(), 0);
  const result = await deleteMessage(recipient, messageId);
  assert.equal(result.mode, "self");
  assert.deepEqual(message.hiddenFor, [recipient.id]);
  assert.equal(updateConversation.mock.callCount(), 2);
  assert.equal((await listMessagesForConversation(recipient, conversation._id)).messages.length, 0);
  assert.equal((await listMessagesForConversation(sender, conversation._id)).messages.length, 1);
  assert.equal(message.content, "Original message");
  assert.equal(message.storedFilePath, "/original-attachment.pdf");
});

test("a direct conversation can only be removed for the requesting account", async (t) => {
  mockConversation(t);
  const markPersonal = t.mock.method(MemberState, "updateOne", async () => {});
  const deleteMessages = t.mock.method(Message, "updateMany", async () => {});
  t.mock.method(AuditLog, "create", async () => {});

  await assert.rejects(
    deleteConversation(recipient, conversation._id, { scope: "global" }),
    { statusCode: 403 },
  );
  const result = await deleteConversation(recipient, conversation._id);
  assert.equal(result.mode, "self_deleted");
  assert.deepEqual(markPersonal.mock.calls[0].arguments[0], {
    conversationId: conversation._id,
    userId: recipient.id,
  });
  assert.equal(deleteMessages.mock.callCount(), 0);
});

test("the sender can explicitly delete their own message for everyone", async (t) => {
  mockConversation(t);
  const message = {
    _id: messageId,
    conversationId: conversation._id,
    senderId: sender.id,
    content: "Original message",
    save: async () => {},
  };
  t.mock.method(Message, "findById", () => ({ exec: async () => message }));
  t.mock.method(Message, "findOne", () => {
    const query = {
      sort: () => query,
      populate: () => query,
      exec: async () => null,
    };
    return query;
  });
  t.mock.method(Conversation, "updateOne", async () => {});
  t.mock.method(AuditLog, "create", async () => {});
  const result = await deleteMessage(sender, messageId, { scope: "global" });
  assert.equal(result.mode, "global");
  assert.equal(message.isDeleted, true);
  assert.equal(message.content, "");
});
