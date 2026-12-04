const fs = require("fs");
const path = require("path");
const { Types } = require("mongoose");
const logger = require("../utils/logger");
const ConversationMemberState = require("../chat/models/conversation-member-state.model");

let firebaseAdmin = null;
try {
  firebaseAdmin = require("firebase-admin");
} catch (_) {
  firebaseAdmin = null;
}

const PushDevice = require("../models/push-device.model");

let cachedMessaging = null;
let loggedMessagingInitError = false;

function normalizePlatform(value) {
  const normalized = String(value || "")
    .trim()
    .toLowerCase();
  if (normalized === "android" || normalized === "ios") {
    return normalized;
  }
  return "unknown";
}

function loadServiceAccountFromEnv() {
  const rawJson = String(process.env.FIREBASE_SERVICE_ACCOUNT_JSON || "").trim();
  if (rawJson) {
    return JSON.parse(rawJson);
  }

  const rawBase64 = String(
    process.env.FIREBASE_SERVICE_ACCOUNT_BASE64 || ""
  ).trim();
  if (rawBase64) {
    return JSON.parse(Buffer.from(rawBase64, "base64").toString("utf8"));
  }

  const rawPath = String(process.env.FIREBASE_SERVICE_ACCOUNT_PATH || "").trim();
  if (rawPath && fs.existsSync(rawPath)) {
    return JSON.parse(fs.readFileSync(rawPath, "utf8"));
  }

  // Check fallback locations: DATA_DIR, exe directory, working directory
  const candidateDirs = [
    process.env.DATA_DIR,
    path.dirname(process.execPath || ""),
    process.cwd(),
    path.resolve(__dirname, "../..")
  ].filter(Boolean);

  const candidateFilenames = [
    "ismart-messenger-firebase-adminsdk-fbsvc-4ab072fea4.json",
    "firebase-service-account.json"
  ];

  for (const dir of candidateDirs) {
    for (const filename of candidateFilenames) {
      const fullCandidate = path.join(dir, filename);
      if (fs.existsSync(fullCandidate)) {
        try {
          return JSON.parse(fs.readFileSync(fullCandidate, "utf8"));
        } catch (_) {}
      }
    }
  }

  try {
    return require("../../ismart-messenger-firebase-adminsdk-fbsvc-4ab072fea4.json");
  } catch (err) {
    // ignore
  }

  return null;
}

function getMessaging() {
  if (process.env.PUSH_NOTIFICATIONS_ENABLED === "false") return null;
  if (cachedMessaging) {
    return cachedMessaging;
  }
  if (!firebaseAdmin) {
    return null;
  }

  try {
    const app =
      firebaseAdmin.apps.length > 0
        ? firebaseAdmin.app()
        : firebaseAdmin.initializeApp({
            credential: (() => {
              const serviceAccount = loadServiceAccountFromEnv();
              if (serviceAccount) {
                return firebaseAdmin.credential.cert(serviceAccount);
              }
              return firebaseAdmin.credential.applicationDefault();
            })(),
          });
    cachedMessaging = app.messaging();
    return cachedMessaging;
  } catch (error) {
    // Push is optional; surface the misconfiguration once so it does not fail
    // silently forever, but keep the app running without push delivery.
    if (!loggedMessagingInitError) {
      loggedMessagingInitError = true;
      logger.warn("push.messaging_init_failed", {
        errorName: error?.name,
        errorMessage: error?.message,
      });
    }
    return null;
  }
}

function buildChatBody(message) {
  const content = String(message?.content || "").replace(/[\r\n]+/g, " ").trim();
  if (content) {
    return content.slice(0, 160);
  }

  const fileName = String(message?.fileName || "").trim();
  if (fileName) {
    return `Attachment: ${fileName}`.slice(0, 160);
  }

  return "You have received a new chat message.";
}

function normalizeNotificationToneId(value) {
  const normalized = String(value || "").trim().toLowerCase();
  if (
    normalized === "default" ||
    normalized === "chime" ||
    normalized === "alert" ||
    normalized === "silent"
  ) {
    return normalized;
  }
  return "default";
}

function androidChannelIdForToneId(toneId) {
  switch (normalizeNotificationToneId(toneId)) {
    case "chime":
      return "chat_messages_chime_v1";
    case "alert":
      return "chat_messages_alert_v1";
    case "silent":
      return "chat_messages_silent_v1";
    default:
      return "chat_messages_default_v1";
  }
}

const CUSTOM_CHANNEL_PATTERN = /^[a-z0-9_]{1,64}$/;

// Resolves the sound for one device. conversationType null means a
// non-chat push (ticket, reminder), which always uses the message tone.
function chatSoundSettings(device = {}, conversationType = null) {
  const groupChat =
    conversationType != null &&
    ["group", "department", "broadcast"].includes(conversationType);
  const useGroup = groupChat && Boolean(device.groupNotificationToneId);
  const toneId = normalizeNotificationToneId(
    useGroup ? device.groupNotificationToneId : device.notificationToneId,
  );
  const customChannel = String(
    (useGroup ? device.groupAndroidChannelId : device.androidChannelId) || "",
  ).trim();
  const androidChannelId = CUSTOM_CHANNEL_PATTERN.test(customChannel)
    ? customChannel
    : androidChannelIdForToneId(toneId);
  const systemSound = useGroup
    ? device.groupIosSystemSound === true
    : device.iosSystemSound === true;
  const apnsSound =
    toneId === "silent" ? null : systemSound ? "default" : iosSoundForToneId(toneId);
  return { androidChannelId, apnsSound };
}

function iosSoundForToneId(toneId) {
  switch (normalizeNotificationToneId(toneId)) {
    case "chime":
      return "chime_tone.caf";
    case "alert":
      return "alert_tone.caf";
    case "silent":
      return null;
    default:
      return "default_tone.caf";
  }
}

function buildApnsPayload({ toneId, sound = iosSoundForToneId(toneId), threadId, collapseId, category, badge } = {}) {
  const aps = {
    ...(threadId ? { threadId } : {}),
    ...(category ? { category } : {}),
    ...(Number.isInteger(badge) ? { badge } : {}),
    ...(sound ? { sound } : {}),
  };
  const headers = {
    "apns-push-type": "alert",
    "apns-priority": "10",
    ...(collapseId ? { "apns-collapse-id": collapseId } : {}),
  };
  return { headers, payload: { aps } };
}

async function getUnreadBadgeCounts(userIds) {
  const ids = [...new Set(userIds)].filter((id) => Types.ObjectId.isValid(id));
  if (ids.length === 0) return new Map();
  try {
    const totals = await ConversationMemberState.aggregate([
      { $match: {
        userId: { $in: ids.map((id) => new Types.ObjectId(id)) },
        isDeleted: { $ne: true },
        membershipStatus: { $in: ["active", null] },
        unreadCount: { $gt: 0 },
      } },
      { $group: { _id: "$userId", total: { $sum: "$unreadCount" } } },
    ]);
    const counts = new Map(ids.map((id) => [id, 0]));
    for (const { _id, total } of totals) counts.set(String(_id), total);
    return counts;
  } catch (error) {
    logger.warn("Could not load unread counts for push notifications", { message: error?.message });
    return new Map();
  }
}

function groupPushDevicesByAndroidChannel(devices = [], conversationType, perRecipient = false) {
  const grouped = new Map();
  for (const entry of devices) {
    const token = String(entry?.token || "").trim();
    if (!token) {
      continue;
    }
    const platform = normalizePlatform(entry?.platform);
    const { androidChannelId, apnsSound } = chatSoundSettings(entry, conversationType);
    let bucketKey = `other:${platform}`;
    if (platform === "android") {
      bucketKey = `android:${androidChannelId}`;
    } else if (platform === "ios") {
      const recipient = perRecipient ? normalizeUserId(entry.userId) : "";
      bucketKey = `ios:${apnsSound || "silent"}:${recipient}`;
    }
    const bucket = grouped.get(bucketKey) || [];
    bucket.push(entry);
    grouped.set(bucketKey, bucket);
  }
  return [...grouped.values()];
}

function normalizeUserId(value) {
  if (!value) {
    return "";
  }
  if (typeof value === "object") {
    return String(value._id || value.id || value.userId || "").trim();
  }
  const text = String(value).trim();
  return /^[a-f0-9]{24}$/i.test(text) ? text : "";
}

function normalizeUserIds(values = []) {
  return [
    ...new Set(
      (values || [])
        .map(normalizeUserId)
        .filter(Boolean),
    ),
  ];
}

async function disableInvalidTokens(tokens) {
  if (!tokens.length) {
    return;
  }
  await PushDevice.updateMany(
    { token: { $in: tokens } },
    {
      $set: {
        isActive: false,
      },
    }
  );
}

async function sendChatPushNotifications({
  recipientUserIds = [],
  conversation = null,
  message = null,
  senderName = "New message",
  shouldNotifyUser = null,
} = {}) {
  const messaging = getMessaging();
  if (!messaging) {
    return { enabled: false, sentCount: 0, skippedCount: recipientUserIds.length };
  }

  if (message?.metadata?.silent === true) {
    return { enabled: true, sentCount: 0, skippedCount: recipientUserIds.length };
  }

  const userIds = normalizeUserIds(recipientUserIds);
  if (userIds.length === 0) {
    return { enabled: true, sentCount: 0, skippedCount: 0 };
  }

  let allowedUserIds =
    typeof shouldNotifyUser === "function"
      ? userIds.filter((userId) => shouldNotifyUser(userId) === true)
      : userIds;

  if (allowedUserIds.length > 0 && conversation && message) {
    const mentions = message.metadata?.mentions || [];
    const now = new Date();
    const memberStates = await ConversationMemberState.find(
      {
        conversationId: conversation._id || conversation.id,
        userId: { $in: allowedUserIds },
        isMuted: true,
        $or: [{ mutedUntil: null }, { mutedUntil: { $gt: now } }],
      },
      "userId"
    ).lean();

    const mutedUserIds = new Set(
      memberStates.map((doc) => doc.userId.toString())
    );

    allowedUserIds = allowedUserIds.filter((userId) => {
      if (!mutedUserIds.has(userId)) {
        return true;
      }
      if (mentions.includes(userId)) {
        return true;
      }
      return false;
    });
  }

  if (allowedUserIds.length === 0) {
    return { enabled: true, sentCount: 0, skippedCount: userIds.length };
  }

  const devices = await PushDevice.find(
    {
      userId: { $in: allowedUserIds },
      isActive: true,
      isLoggedOut: { $ne: true },
      token: { $ne: null },
    },
    "userId token platform notificationToneId groupNotificationToneId androidChannelId groupAndroidChannelId iosSystemSound groupIosSystemSound"
  ).lean();

  const conversationType = conversation?.type || "direct";
  const iosUserIds = devices
    .filter((device) => normalizePlatform(device.platform) === "ios")
    .map((device) => normalizeUserId(device.userId));
  const badgeCounts = await getUnreadBadgeCounts(iosUserIds);
  const deviceGroups = groupPushDevicesByAndroidChannel(devices, conversationType, true);
  const uniqueTokens = [
    ...new Set(devices.map((entry) => String(entry.token || "").trim()).filter(Boolean)),
  ];
  if (uniqueTokens.length === 0) {
    return {
      enabled: true,
      sentCount: 0,
      skippedCount: userIds.length,
    };
  }

  const invalidTokens = [];
  let successCount = 0;
  let failureCount = 0;

  for (const deviceGroup of deviceGroups) {
    const groupTokens = [
      ...new Set(deviceGroup.map((entry) => String(entry.token || "").trim()).filter(Boolean)),
    ];
    const firstDevice = deviceGroup[0] || {};
    const iosRecipientId = normalizePlatform(firstDevice.platform) === "ios"
      ? normalizeUserId(firstDevice.userId) : "";
    const { androidChannelId, apnsSound } = chatSoundSettings(firstDevice, conversationType);

    const convId = String(message?.conversationId || conversation?.id || "").trim();

    for (let index = 0; index < groupTokens.length; index += 500) {
      const batch = groupTokens.slice(index, index + 500);
      const response = await messaging.sendEachForMulticast({
        tokens: batch,
        notification: {
          title: String(senderName || "New message").slice(0, 120),
          body: buildChatBody(message),
        },
        data: {
          type: "chat",
          conversationType,
          conversationId: convId,
          messageId: String(message?.id || "").trim(),
          senderId: String(message?.senderId || "").trim(),
          ...(iosRecipientId ? { recipientUserId: iosRecipientId } : {}),
        },
        android: {
          priority: "high",
          collapseKey: `chat_${convId}`,
          notification: {
            channelId: androidChannelId || "chat_messages_default_v1",
            priority: "high",
            tag: `chat_${convId}`,
          },
        },
        apns: buildApnsPayload({
          sound: apnsSound,
          threadId: convId ? `chat_${convId}` : undefined,
          collapseId: convId ? `chat_${convId}` : undefined,
          category: "chat_reply_category",
          badge: badgeCounts.get(iosRecipientId),
        }),
      });

      successCount += response.successCount || 0;
      failureCount += response.failureCount || 0;
      const providerErrors = new Set();
      response.responses.forEach((entry, responseIndex) => {
        if (entry.success) {
          return;
        }
        const code = String(entry.error?.code || "");
        if (
          code === "messaging/registration-token-not-registered" ||
          code === "messaging/invalid-registration-token"
        ) {
          invalidTokens.push(batch[responseIndex]);
        } else if (code) {
          providerErrors.add(code);
        }
      });
      if (providerErrors.size > 0) {
        logger.warn("chat.push.provider_rejected", {
          platform: normalizePlatform(firstDevice.platform),
          codes: [...providerErrors],
          failureCount: response.failureCount,
        });
      }
    }
  }

  await disableInvalidTokens(invalidTokens);

  return {
    enabled: true,
    sentCount: successCount,
    skippedCount: Math.max(0, userIds.length - allowedUserIds.length),
    failureCount,
  };
}

async function sendChatReactionPushNotifications({
  recipientUserIds = [],
  conversationId = "",
  conversationType = "direct",
  messageId = "",
  emoji = "",
  reactorName = "",
  shouldNotifyUser = null,
} = {}) {
  const messaging = getMessaging();
  if (!messaging) {
    return { enabled: false, sentCount: 0, skippedCount: recipientUserIds.length };
  }

  const userIds = normalizeUserIds(recipientUserIds);
  if (userIds.length === 0) {
    return { enabled: true, sentCount: 0, skippedCount: 0 };
  }

  const allowedUserIds =
    typeof shouldNotifyUser === "function"
      ? userIds.filter((userId) => shouldNotifyUser(userId) === true)
      : userIds;
  if (allowedUserIds.length === 0) {
    return { enabled: true, sentCount: 0, skippedCount: userIds.length };
  }

  const devices = await PushDevice.find(
    {
      userId: { $in: allowedUserIds },
      isActive: true,
      isLoggedOut: { $ne: true },
      token: { $ne: null },
    },
    "userId token platform notificationToneId groupNotificationToneId androidChannelId groupAndroidChannelId iosSystemSound groupIosSystemSound"
  ).lean();

  const deviceGroups = groupPushDevicesByAndroidChannel(devices, conversationType);
  const uniqueTokens = [
    ...new Set(devices.map((entry) => String(entry.token || "").trim()).filter(Boolean)),
  ];
  if (uniqueTokens.length === 0) {
    return {
      enabled: true,
      sentCount: 0,
      skippedCount: userIds.length,
    };
  }

  const title = String(reactorName || "تفاعل جديد").slice(0, 120);
  const body = `تفاعل على رسالتك: ${String(emoji || "❤️").slice(0, 16)}`.slice(0, 160);
  const invalidTokens = [];
  let successCount = 0;
  let failureCount = 0;

  for (const deviceGroup of deviceGroups) {
    const groupTokens = [
      ...new Set(deviceGroup.map((entry) => String(entry.token || "").trim()).filter(Boolean)),
    ];
    const firstDevice = deviceGroup[0] || {};
    const { androidChannelId, apnsSound } = chatSoundSettings(firstDevice, conversationType);

    for (let index = 0; index < groupTokens.length; index += 500) {
      const batch = groupTokens.slice(index, index + 500);
      const response = await messaging.sendEachForMulticast({
        tokens: batch,
        notification: {
          title,
          body,
        },
        data: {
          type: "chat_reaction",
          conversationType,
          conversationId: String(conversationId || "").trim(),
          messageId: String(messageId || "").trim(),
          emoji: String(emoji || "").trim().slice(0, 16),
        },
        android: {
          priority: "high",
          notification: {
            channelId: androidChannelId || "chat_messages_default_v1",
            priority: "high",
            tag: `chat_${String(conversationId || "").trim()}`,
          },
        },
        apns: buildApnsPayload({
          sound: apnsSound,
          threadId: conversationId ? `chat_${String(conversationId).trim()}` : undefined,
          category: "chat_reply_category",
        }),
      });

      successCount += response.successCount || 0;
      failureCount += response.failureCount || 0;
      response.responses.forEach((entry, responseIndex) => {
        if (entry.success) {
          return;
        }
        const code = String(entry.error?.code || "");
        if (
          code === "messaging/registration-token-not-registered" ||
          code === "messaging/invalid-registration-token"
        ) {
          invalidTokens.push(batch[responseIndex]);
        }
      });
    }
  }

  await disableInvalidTokens(invalidTokens);

  return {
    enabled: true,
    sentCount: successCount,
    skippedCount: Math.max(0, userIds.length - allowedUserIds.length),
    failureCount,
  };
}

async function sendTicketPushNotifications({
  recipientUserIds = [],
  ticket = null,
  action = "",
  title = "تحديث تذكرة",
  body = "",
} = {}) {
  const messaging = getMessaging();
  if (!messaging) {
    return { enabled: false, sentCount: 0, skippedCount: recipientUserIds.length };
  }

  const userIds = normalizeUserIds(recipientUserIds);
  if (userIds.length === 0) {
    return { enabled: true, sentCount: 0, skippedCount: 0 };
  }

  const devices = await PushDevice.find(
    {
      userId: { $in: userIds },
      isActive: true,
      isLoggedOut: { $ne: true },
      token: { $ne: null },
    },
    "userId token platform notificationToneId groupNotificationToneId androidChannelId groupAndroidChannelId iosSystemSound groupIosSystemSound"
  ).lean();

  const deviceGroups = groupPushDevicesByAndroidChannel(devices);
  const uniqueTokens = [
    ...new Set(devices.map((entry) => String(entry.token || "").trim()).filter(Boolean)),
  ];
  if (uniqueTokens.length === 0) {
    return { enabled: true, sentCount: 0, skippedCount: userIds.length };
  }

  const invalidTokens = [];
  let successCount = 0;
  let failureCount = 0;
  const ticketId = String(ticket?.id || ticket?._id || "").trim();
  const ticketNumber = String(ticket?.ticketNumber || "").trim();

  for (const deviceGroup of deviceGroups) {
    const groupTokens = [
      ...new Set(deviceGroup.map((entry) => String(entry.token || "").trim()).filter(Boolean)),
    ];
    const firstDevice = deviceGroup[0] || {};
    const { androidChannelId, apnsSound } = chatSoundSettings(firstDevice);

    for (let index = 0; index < groupTokens.length; index += 500) {
      const batch = groupTokens.slice(index, index + 500);
      const response = await messaging.sendEachForMulticast({
        tokens: batch,
        notification: {
          title: String(title || "تحديث تذكرة").slice(0, 120),
          body: String(body || ticket?.title || "يوجد تحديث على التذاكر").slice(0, 160),
        },
        data: {
          type: "ticket",
          ticketId,
          ticketNumber,
          action: String(action || "").trim(),
          title: String(title || "").slice(0, 120),
          body: String(body || ticket?.title || "").slice(0, 160),
        },
        android: {
          priority: "high",
          notification: {
            channelId: androidChannelId || "chat_messages_default_v1",
            priority: "high",
            tag: `ticket_${ticketId}`,
          },
        },
        apns: buildApnsPayload({
          sound: apnsSound,
          threadId: ticketId ? `ticket_${ticketId}` : undefined,
        }),
      });

      successCount += response.successCount || 0;
      failureCount += response.failureCount || 0;
      response.responses.forEach((entry, responseIndex) => {
        if (entry.success) return;
        const code = String(entry.error?.code || "");
        if (
          code === "messaging/registration-token-not-registered" ||
          code === "messaging/invalid-registration-token"
        ) {
          invalidTokens.push(batch[responseIndex]);
        }
      });
    }
  }

  await disableInvalidTokens(invalidTokens);
  return { enabled: true, sentCount: successCount, skippedCount: 0, failureCount };
}

function normalizeChannelId(value) {
  const text = String(value || "").trim();
  return CUSTOM_CHANNEL_PATTERN.test(text) ? text : null;
}

async function registerPushDevice(actor, payload = {}) {
  const token = String(payload.token || "").trim();
  if (!token) {
    return null;
  }

  const deviceId = String(payload.deviceId || "").trim() || null;
  if (deviceId) {
    await PushDevice.updateMany(
      {
        userId: actor.id,
        deviceId,
        token: { $ne: token },
      },
      {
        $set: {
          isActive: false,
        },
      }
    );
  }

  return PushDevice.findOneAndUpdate(
    { token },
    {
      $set: {
        userId: actor.id,
        token,
        platform: normalizePlatform(payload.platform),
        deviceId,
        deviceName: String(payload.deviceName || "").trim() || null,
        appVersion: String(payload.appVersion || "").trim() || null,
        notificationToneId: normalizeNotificationToneId(
          payload.notificationToneId
        ),
        ...(payload.groupNotificationToneId != null ? {
          groupNotificationToneId: normalizeNotificationToneId(payload.groupNotificationToneId),
        } : {}),
        androidChannelId: normalizeChannelId(payload.androidChannelId),
        groupAndroidChannelId: normalizeChannelId(payload.groupAndroidChannelId),
        iosSystemSound: payload.iosSystemSound === true,
        groupIosSystemSound: payload.groupIosSystemSound === true,
        isActive: true,
        isLoggedOut: false,
        unreadSinceLogout: 0,
        lastSeenAt: new Date(),
      },
    },
    {
      upsert: true,
      new: true,
      setDefaultsOnInsert: true,
    }
  ).lean();
}

async function unregisterPushDevice(actor, payload = {}) {
  const token = String(payload.token || "").trim();
  const deviceId = String(payload.deviceId || "").trim();
  const query = { userId: actor.id };
  if (token) {
    query.token = token;
  } else if (deviceId) {
    query.deviceId = deviceId;
  } else {
    return false;
  }

  await PushDevice.updateMany(
    query,
    {
      $set: {
        isActive: false,
        isLoggedOut: true,
        unreadSinceLogout: 0,
      },
    }
  );
  return true;
}

// iOS rations background pushes per app. Sending one for every message the
// user sends or every seen event exhausts that budget, after which iOS drops
// them (notifications stay on the lock screen). Coalesce per chat.
const DISMISS_THROTTLE_MS = 15000;
const recentDismissals = new Map();

function claimDismissSlot(key) {
  const now = Date.now();
  const last = recentDismissals.get(key);
  if (last && now - last < DISMISS_THROTTLE_MS) {
    return false;
  }
  recentDismissals.set(key, now);
  if (recentDismissals.size > 5000) {
    for (const [entryKey, at] of recentDismissals) {
      if (now - at >= DISMISS_THROTTLE_MS) recentDismissals.delete(entryKey);
    }
  }
  return true;
}

async function sendDismissPushNotification({
  userId = "",
  conversationId = "",
  throttle = false,
} = {}) {
  const messaging = getMessaging();
  if (!messaging) {
    return;
  }
  const uid = normalizeUserId(userId);
  const convId = String(conversationId || "").trim();
  if (!uid || !convId || (throttle && !claimDismissSlot(`${uid}:${convId}`))) {
    return;
  }

  const devices = await PushDevice.find(
    {
      userId: uid,
      isActive: true,
      isLoggedOut: { $ne: true },
      token: { $ne: null },
    },
    "token platform"
  ).lean();

  const uniqueTokens = [
    ...new Set(devices.map((d) => String(d.token || "").trim()).filter(Boolean)),
  ];
  if (uniqueTokens.length === 0) {
    return;
  }

  const badge = devices.some((device) => normalizePlatform(device.platform) === "ios")
    ? (await getUnreadBadgeCounts([uid])).get(uid)
    : undefined;
  for (let index = 0; index < uniqueTokens.length; index += 500) {
    const batch = uniqueTokens.slice(index, index + 500);
    try {
      await messaging.sendEachForMulticast({
        tokens: batch,
        data: {
          type: "dismiss_chat",
          ...(badge == null ? {} : { badgeCount: String(badge) }),
          conversationId: convId,
        },
        android: {
          priority: "high",
          collapseKey: `dismiss_${convId}`,
        },
        apns: {
          headers: {
            "apns-priority": "5",
            "apns-push-type": "background",
            "apns-collapse-id": `dismiss_${convId}`,
          },
          payload: {
            aps: {
              contentAvailable: true,
            },
          },
        },
      });
    } catch (_) {}
  }
}

async function sendReminderPushNotifications({
  recipientUserIds = [],
  reminder = null,
  title = "⏰ تذكير برسالة",
  body = "",
} = {}) {
  const messaging = getMessaging();
  if (!messaging) {
    return { enabled: false, sentCount: 0, skippedCount: recipientUserIds.length };
  }

  const userIds = normalizeUserIds(recipientUserIds);
  if (userIds.length === 0) {
    return { enabled: true, sentCount: 0, skippedCount: 0 };
  }

  const devices = await PushDevice.find(
    {
      userId: { $in: userIds },
      isActive: true,
      isLoggedOut: { $ne: true },
      token: { $ne: null },
    },
    "userId token platform notificationToneId groupNotificationToneId androidChannelId groupAndroidChannelId iosSystemSound groupIosSystemSound"
  ).lean();

  const deviceGroups = groupPushDevicesByAndroidChannel(devices);
  const uniqueTokens = [
    ...new Set(devices.map((entry) => String(entry.token || "").trim()).filter(Boolean)),
  ];
  if (uniqueTokens.length === 0) {
    return { enabled: true, sentCount: 0, skippedCount: userIds.length };
  }

  const conversationId = String(reminder?.conversationId || "").trim();
  const messageId = String(reminder?.messageId || "").trim();

  for (const deviceGroup of deviceGroups) {
    const groupTokens = [
      ...new Set(deviceGroup.map((entry) => String(entry.token || "").trim()).filter(Boolean)),
    ];
    const firstDevice = deviceGroup[0] || {};
    const { androidChannelId, apnsSound } = chatSoundSettings(firstDevice);

    for (let index = 0; index < groupTokens.length; index += 500) {
      const batch = groupTokens.slice(index, index + 500);
      try {
        await messaging.sendEachForMulticast({
          tokens: batch,
          notification: {
            title: String(title).slice(0, 120),
            body: String(body).slice(0, 160),
          },
          data: {
            type: "chat_reminder",
            conversationId,
            messageId,
            reminderId: String(reminder?.id || "").trim(),
            title: String(title).slice(0, 120),
            body: String(body).slice(0, 160),
          },
          android: {
            priority: "high",
            notification: {
              channelId: androidChannelId || "chat_messages_default_v1",
              priority: "high",
              tag: `reminder_${messageId || conversationId}`,
            },
          },
          apns: buildApnsPayload({
            sound: apnsSound,
            threadId: conversationId ? `chat_${conversationId}` : undefined,
          }),
        });
      } catch (_) {}
    }
  }

  return { enabled: true, sentCount: uniqueTokens.length, skippedCount: 0 };
}

module.exports = {
  registerPushDevice,
  unregisterPushDevice,
  sendChatPushNotifications,
  sendChatReactionPushNotifications,
  sendTicketPushNotifications,
  sendReminderPushNotifications,
  sendDismissPushNotification,
};
