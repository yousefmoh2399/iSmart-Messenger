const assert = require("node:assert/strict");
const test = require("node:test");

test("chat pushes select the recipient's tone for the conversation type", async (t) => {
  const PushDevice = require("../src/models/push-device.model");
  const MemberState = require("../src/chat/models/conversation-member-state.model");
  const payloads = [];
  const adminPath = require.resolve("firebase-admin");
  require(adminPath);
  const adminModule = require.cache[adminPath];
  const originalAdmin = adminModule.exports;
  const servicePath = require.resolve("../src/services/push-notification.service");
  t.after(() => {
    adminModule.exports = originalAdmin;
    delete require.cache[servicePath];
  });
  adminModule.exports = {
    apps: [{}],
    app: () => ({
      messaging: () => ({
        async sendEachForMulticast(payload) {
          payloads.push(payload);
          return {
            successCount: payload.tokens.length,
            failureCount: 0,
            responses: payload.tokens.map(() => ({ success: true })),
          };
        },
      }),
    }),
  };
  const {
    sendChatPushNotifications,
    sendChatReactionPushNotifications,
    sendDismissPushNotification,
  } = require(servicePath);

  t.mock.method(MemberState, "find", () => ({ lean: async () => [] }));
  t.mock.method(MemberState, "aggregate", async () => [
    { _id: "66f000000000000000000001", total: 7 },
    { _id: "66f000000000000000000003", total: 2 },
  ]);
  t.mock.method(PushDevice, "find", () => ({
    lean: async () => [
      { platform: "android", token: "android", notificationToneId: "chime",
        groupNotificationToneId: "alert" },
      { platform: "ios", userId: "66f000000000000000000001", token: "ios", notificationToneId: "alert",
        groupNotificationToneId: "silent" },
      { platform: "ios", userId: "66f000000000000000000003", token: "ios-other", notificationToneId: "alert" },
      { platform: "ios", token: "ios-system", notificationToneId: "chime",
        iosSystemSound: true },
    ],
  }));
  const recipientUserIds = ["66f000000000000000000001"];
  const conversationId = "66f000000000000000000002";
  const message = { id: "message", conversationId, content: "Hello" };
  const forToken = (token) => payloads.find((payload) => payload.tokens.includes(token));

  await sendChatPushNotifications({
    recipientUserIds, conversation: { id: conversationId, type: "direct" }, message,
  });
  assert.equal(forToken("android").android.notification.channelId, "chat_messages_chime_v1");
  assert.equal(forToken("ios").apns.payload.aps.sound, "alert_tone.caf");
  assert.equal(forToken("ios").apns.payload.aps.badge, 7);
  assert.equal(forToken("ios").data.recipientUserId, recipientUserIds[0]);
  assert.equal(forToken("ios-other").apns.payload.aps.badge, 2);
  assert.deepEqual(forToken("ios").tokens, ["ios"]);
  assert.equal(forToken("ios-system").apns.payload.aps.sound, "default");

  payloads.length = 0;
  await sendChatPushNotifications({
    recipientUserIds, conversation: { id: conversationId, type: "group" }, message,
  });
  assert.equal(forToken("android").android.notification.channelId, "chat_messages_alert_v1");
  assert.equal(forToken("android").data.conversationType, "group");
  assert.equal("sound" in forToken("ios").apns.payload.aps, false);
  assert.equal(forToken("ios-system").apns.payload.aps.sound, "default");

  payloads.length = 0;
  await sendChatReactionPushNotifications({
    recipientUserIds, conversationId, conversationType: "broadcast", messageId: "message",
  });
  assert.equal(forToken("android").android.notification.channelId, "chat_messages_alert_v1");
  assert.equal("sound" in forToken("ios").apns.payload.aps, false);

  payloads.length = 0;
  await sendDismissPushNotification({
    userId: recipientUserIds[0],
    conversationId,
  });
  assert.equal(forToken("android").data.type, "dismiss_chat");
  assert.equal(forToken("ios").data.badgeCount, "7");
  assert.equal(forToken("android").data.conversationId, conversationId);
  assert.equal(forToken("android").android.collapseKey, `dismiss_${conversationId}`);
  assert.equal(forToken("ios").apns.headers["apns-collapse-id"], `dismiss_${conversationId}`);
  assert.notEqual(
    forToken("android").android.collapseKey,
    `chat_${conversationId}`,
  );
});
