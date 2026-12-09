const fs = require("fs");
const { Server } = require("socket.io");
const jwt = require("jsonwebtoken");
const User = require("../../models/user.model");
const DeviceSession = require("../../models/device-session.model");
const Conversation = require("../models/conversation.model");
const { jwtSecret, corsOrigin } = require("../../config/env");
const { resolveStoredUploadPath } = require("../../utils/storage-paths");
const logger = require("../../utils/logger");
const printJobStore = require("../services/print-job-store");
const {
  getConversationById,
  getConversationSnapshotForUserId,
  createMessage,
  markConversationDelivered,
  markPendingDeliveriesForUser,
  markConversationSeen,
  getConversationRoom,
  assertConversationAccess,
  getUserPresence,
} = require("../services/chat.service");
const { getEffectivePermissionsForUser } = require("../services/role.service");
const { AUTH_USER_PROJECTION } = require("../../middleware/auth.middleware");
const {
  findClientSession, getVersionPolicies, getExactVersionRules, findVersionBlock, versionBlockError,
  requireSupportedVersion, versionFromElectronAgent,
} = require("../../admin/updates/version-policy.service");
const {
  getUnreadCountsForUser,
  getConversationState,
} = require("../services/chat-member-state.service");
const {
  setUserPresence,
  touchUserActivity,
} = require("../../services/user.service");
const { getChatTransferForUser } = require("../services/chat-transfer.service");
const { recordSocketTelemetry } = require("../../middleware/request-telemetry.middleware");
const {
  sendChatPushNotifications,
  sendDismissPushNotification,
  sendTicketPushNotifications,
  sendReminderPushNotifications,
} = require("../../services/push-notification.service");

const typingState = new Map();
const typingTimeouts = new Map();
const userReminderTimers = new Map();
let activeIOInstance = null;
const userSockets = new Map();
const socketPresence = new Map();
const socketClientType = new Map();
const publishedPresenceState = new Map();
const pendingPresenceWrites = new Map();
const pendingOfflineTimers = new Map();
const PRESENCE_OFFLINE_GRACE_MS = Math.max(
  0,
  Number(process.env.PRESENCE_OFFLINE_GRACE_MS) || 4000,
);
const printerCatalogByUser = new Map();
const printJobOwnerById = new Map();
const desktopStorageByUser = new Map();
const clipboardHistoryByUser = new Map();
const saveJobOwnerById = new Map();
const receiveJobOwnerById = new Map();
const SOCKET_MAX_PAYLOAD_BYTES =
  Number(process.env.SOCKET_MAX_PAYLOAD_BYTES) || 96 * 1024 * 1024;
const ADMIN_TRANSFER_MAX_BYTES = 200 * 1024 * 1024;
const USER_TRANSFER_MAX_BYTES = 30 * 1024 * 1024;

function normalizeClientType(value) {
  const normalized = String(value || "")
    .trim()
    .toLowerCase();
  if (
    normalized === "desktop" ||
    normalized === "mobile" ||
    normalized === "web"
  ) {
    return normalized;
  }
  return "unknown";
}

function emitPresence(io, userId, isOnline, status, extra = {}) {
  const payload = {
    userId,
    isOnline,
    presenceStatus: status,
    ...extra,
  };
  io.to("lobby").emit("presence_updated", payload);
  io.to("lobby").emit(isOnline ? "user_online" : "user_offline", payload);
}

function cancelPendingOfflinePublish(userId) {
  const uid = String(userId || "").trim();
  if (!uid) return false;
  const existing = pendingOfflineTimers.get(uid);
  if (existing) {
    clearTimeout(existing);
    pendingOfflineTimers.delete(uid);
    return true;
  }
  return false;
}

function scheduleOfflineGracePublish(
  io,
  userId,
  graceMs = PRESENCE_OFFLINE_GRACE_MS,
  extra = {},
) {
  const uid = String(userId || "").trim();
  if (!uid) return;
  cancelPendingOfflinePublish(uid);

  const runPublish = () => {
    pendingOfflineTimers.delete(uid);
    const activeSockets = pruneUserSockets(io, uid);
    if (activeSockets.size > 0) {
      return Promise.resolve();
    }
    return publishAggregatedPresence(io, uid, {
      lastSeen: new Date().toISOString(),
      ...extra,
    }).catch(() => {});
  };

  if (graceMs <= 0) {
    runPublish();
    return;
  }

  const timer = setTimeout(runPublish, graceMs);
  if (typeof timer.unref === "function") {
    timer.unref();
  }
  pendingOfflineTimers.set(uid, timer);
}

function registerUserSocket(userId, socketId) {
  cancelPendingOfflinePublish(userId);
  const sockets = userSockets.get(userId) || new Set();
  sockets.add(socketId);
  userSockets.set(userId, sockets);
}

function unregisterUserSocket(userId, socketId) {
  const sockets = userSockets.get(userId);
  socketPresence.delete(socketId);
  socketClientType.delete(socketId);
  if (!sockets) {
    return;
  }
  sockets.delete(socketId);
  if (!sockets.size) {
    userSockets.delete(userId);
    // Keep publishedPresenceState until publishAggregatedPresence actually
    // transitions the user offline after the VPN flap grace window.
  }
}

function hasLiveSocketId(io, socketId) {
  const registry = io?.sockets?.sockets;
  if (!registry) {
    return false;
  }
  if (typeof registry.has === "function") {
    return registry.has(socketId);
  }
  if (typeof registry.get === "function") {
    return Boolean(registry.get(socketId));
  }
  if (typeof registry === "object") {
    return Boolean(registry[socketId]);
  }
  return false;
}

function pruneUserSockets(io, userId) {
  const sockets = userSockets.get(userId) || new Set();
  for (const socketId of [...sockets]) {
    if (!hasLiveSocketId(io, socketId)) {
      sockets.delete(socketId);
      socketPresence.delete(socketId);
      socketClientType.delete(socketId);
    }
  }
  if (!sockets.size) {
    userSockets.delete(userId);
  } else {
    userSockets.set(userId, sockets);
  }
  return sockets;
}

function getDesktopSocketIds(io, userId) {
  const sockets = pruneUserSockets(io, userId);
  const desktopSockets = [...sockets].filter(
    (socketId) =>
      socketClientType.get(socketId) === "desktop" &&
      (socketPresence.get(socketId) || "online") !== "offline",
  );
  return desktopSockets.length
    ? [desktopSockets[desktopSockets.length - 1]]
    : [];
}

function getMobileSocketIds(io, userId) {
  const sockets = pruneUserSockets(io, userId);
  return [...sockets].filter(
    (socketId) =>
      socketClientType.get(socketId) === "mobile" &&
      (socketPresence.get(socketId) || "online") !== "offline",
  );
}

function maxTransferBytesForRole(role) {
  return role === "admin" ? ADMIN_TRANSFER_MAX_BYTES : USER_TRANSFER_MAX_BYTES;
}

async function buildInlineTransferPayload(transferMeta, role) {
  if (!transferMeta) {
    return null;
  }
  const allowedBytes = maxTransferBytesForRole(role);
  const declaredSize = Number(transferMeta.fileSize || 0);
  if (
    !Number.isFinite(declaredSize) ||
    declaredSize <= 0 ||
    declaredSize > allowedBytes
  ) {
    return null;
  }
  const resolvedPath = resolveStoredUploadPath(transferMeta.storedFilePath);
  if (!resolvedPath) {
    return null;
  }
  try {
    const bytes = await fs.promises.readFile(resolvedPath);
    if (!bytes.length || bytes.length > allowedBytes) {
      return null;
    }
    return bytes.toString("base64");
  } catch (_) {
    return null;
  }
}

function getUserDeliveryContext(io, userId) {
  const sockets = pruneUserSockets(io, userId);
  let hasDesktop = false;
  let hasMobile = false;
  let hasWeb = false;
  for (const socketId of sockets) {
    if ((socketPresence.get(socketId) || "online") === "offline") {
      continue;
    }
    const clientType = socketClientType.get(socketId);
    if (clientType === "desktop") {
      hasDesktop = true;
    }
    if (clientType === "mobile") {
      hasMobile = true;
    }
    if (clientType === "web") {
      hasWeb = true;
    }
  }
  return {
    hasDesktop,
    hasMobile,
    hasWeb,
  };
}

function getAggregatedPresence(io, userId) {
  const sockets = pruneUserSockets(io, userId);
  if (!sockets || !sockets.size) {
    return { isOnline: false, status: "offline" };
  }

  let hasOnlineSocket = false;
  let hasMeetingSocket = false;
  let hasLunchSocket = false;
  let hasIdleSocket = false;
  for (const socketId of sockets) {
    const status = socketPresence.get(socketId) || "online";
    if (status === "online") {
      hasOnlineSocket = true;
      break;
    }
    if (status === "meeting") {
      hasMeetingSocket = true;
      continue;
    }
    if (status === "lunch") {
      hasLunchSocket = true;
      continue;
    }
    if (status === "idle") {
      hasIdleSocket = true;
    }
  }

  if (hasOnlineSocket) return { isOnline: true, status: "online" };
  if (hasMeetingSocket) return { isOnline: true, status: "meeting" };
  if (hasLunchSocket) return { isOnline: true, status: "lunch" };
  if (hasIdleSocket) return { isOnline: true, status: "idle" };
  return { isOnline: false, status: "offline" };
}

function publishAggregatedPresence(io, userId, extra = {}) {
  const previous = pendingPresenceWrites.get(userId) || Promise.resolve();
  const pending = previous.catch(() => {}).then(() => writeAggregatedPresence(io, userId, extra));
  pendingPresenceWrites.set(userId, pending);
  const clear = () => {
    if (pendingPresenceWrites.get(userId) === pending) pendingPresenceWrites.delete(userId);
  };
  pending.then(clear, clear);
  return pending;
}

async function writeAggregatedPresence(io, userId, extra) {
  const aggregated = getAggregatedPresence(io, userId);
  const nextSignature = `${aggregated.isOnline ? "1" : "0"}:${aggregated.status}`;
  const currentSignature = publishedPresenceState.get(userId);
  if (currentSignature === nextSignature) {
    return;
  }
  await setUserPresence(userId, {
    isOnline: aggregated.isOnline,
    status: aggregated.status,
  });
  if (aggregated.isOnline) {
    publishedPresenceState.set(userId, nextSignature);
  } else {
    publishedPresenceState.delete(userId);
  }

  const latest = getAggregatedPresence(io, userId);
  if (latest.status !== aggregated.status || latest.isOnline !== aggregated.isOnline) {
    return;
  }

  const payload = { ...extra };
  if (aggregated.status === "online") {
    payload.lastActiveAt = payload.lastActiveAt || new Date().toISOString();
  } else if (!aggregated.isOnline) {
    payload.lastSeen = payload.lastSeen || new Date().toISOString();
  }

  emitPresence(io, userId, aggregated.isOnline, aggregated.status, payload);
}

// Debounce map: userId → timestamp of last DB write (P3 performance fix)
const _lastActivityWrite = new Map();
const ACTIVITY_DEBOUNCE_MS = 30_000; // 30 seconds

async function markActive(io, currentUser, socketId) {
  registerUserSocket(currentUser.id, socketId);
  socketPresence.set(socketId, "online");
  try {
    const now = Date.now();
    const lastWrite = _lastActivityWrite.get(currentUser.id) || 0;
    if (now - lastWrite >= ACTIVITY_DEBOUNCE_MS) {
      _lastActivityWrite.set(currentUser.id, now);
      await touchUserActivity(currentUser.id);
    }
    await publishAggregatedPresence(io, currentUser.id, {
      lastActiveAt: new Date().toISOString(),
    });
  } catch (error) {
    logger.warn("chat.presence.mark_active_failed", {
      userId: currentUser?.id,
      errorName: error?.name,
      errorMessage: error?.message,
    });
  }
}

function socketAck(ack, payload) {
  if (typeof ack === "function") {
    ack(payload);
  }
}

function resolveTokenVersion(value) {
  return Number.isInteger(value) && value > 0 ? value : 1;
}

async function resolveSocketUser(socket) {
  const rawToken =
    socket.handshake.auth?.token ||
    socket.handshake.headers?.authorization?.replace(/^Bearer\s+/i, "");

  if (!rawToken) {
    throw new Error("Authentication required.");
  }

  const payload = jwt.verify(rawToken, jwtSecret);
  const user = await User.findById(payload.sub)
    .select(AUTH_USER_PROJECTION)
    .lean();
  if (!user || user.isActive === false) {
    throw new Error("User not found.");
  }
  if (
    resolveTokenVersion(user.tokenVersion) !==
    resolveTokenVersion(payload.tokenVersion)
  ) {
    throw new Error("Session expired. Please login again.");
  }
  if (
    payload.did &&
    payload.did !== "unknown" &&
    Array.isArray(user.refreshSessions) &&
    user.refreshSessions.length > 0 &&
    !user.refreshSessions.some((s) => s && s.deviceUid === payload.did)
  ) {
    throw new Error("Session expired. Please login again.");
  }

  const clientType =
    socket.handshake.auth?.clientType ||
    socket.handshake.headers?.["x-client-type"] ||
    socket.handshake.query?.clientType ||
    "unknown";

  const deviceInfo = socket.handshake.auth?.deviceInfo || {};
  const session = findClientSession(user, payload.did);
  const electronVersion = versionFromElectronAgent(socket.handshake.headers?.["user-agent"]);
  const versionPlatform = electronVersion ? "windows" : session?.platform;
  const versionClient = versionPlatform && {
    platform: versionPlatform,
    appVersion: electronVersion || socket.handshake.auth?.appVersion ||
      (versionPlatform === "windows" ? deviceInfo.appVersion : null) || session?.appVersion,
    deviceUid: session?.deviceUid,
    userId: user._id,
  };
  await requireSupportedVersion(versionClient);
  const deviceUid =
    payload.did ||
    socket.handshake.auth?.deviceUid ||
    socket.handshake.headers?.["x-device-uid"] ||
    null;
  const ipAddress = socket.handshake.headers?.["x-forwarded-for"] || socket.handshake.address || null;

  return {
    id: user._id.toString(),
    username: user.username,
    fullName: user.fullName,
    role: user.role,
    departmentId: user.departmentId ? user.departmentId.toString() : null,
    branchCode: user.branchCode || null,
    branchId: user.branchId ? user.branchId.toString() : null,
    permissions: await getEffectivePermissionsForUser(user),
    clientType: normalizeClientType(clientType),
    deviceUid: deviceUid ? String(deviceUid).trim() : null,
    deviceInfo,
    versionClient,
    ipAddress,
  };
}

function emitMessageToRecipients(io, message, recipientUserIds = []) {
  const recipients = new Set(
    (recipientUserIds || [])
      .concat(
        (message.deliveredTo || []).map(
          (entry) => entry.userId?.toString?.() || entry.userId,
        ),
      )
      .filter(Boolean),
  );

  // Deduplicate across rooms using chained .to() so each socket receives receive_message exactly ONCE
  let messageTarget = io.to(getConversationRoom(message.conversationId));
  if (message.senderId) {
    messageTarget = messageTarget.to(`user:${message.senderId}`);
  }
  for (const userId of recipients) {
    messageTarget = messageTarget.to(`user:${userId}`);
  }
  messageTarget.emit("receive_message", message);

  // Delivery receipts: sender needs to know when delivered!
  for (const userId of recipients) {
    let deliveryTarget = io.to(getConversationRoom(message.conversationId));
    if (message.senderId) {
      deliveryTarget = deliveryTarget.to(`user:${message.senderId}`);
    }
    deliveryTarget.emit("message_delivered", {
      conversationId: message.conversationId,
      messageId: message.id,
      userId,
    });
  }
}

async function emitConversationToUsers(io, conversationId, userIds = []) {
  const uniqueUserIds = [
    ...new Set((userIds || []).map(String).filter(Boolean)),
  ];
  await Promise.all(
    uniqueUserIds.map(async (userId) => {
      try {
        const conversation = await getConversationSnapshotForUserId(
          conversationId,
          userId,
        );
        if (conversation) {
          io.to(`user:${userId}`).emit("conversation_updated", conversation);
        }
      } catch (error) {
        logger.warn("chat.conversation_updated.emit_failed", {
          conversationId: String(conversationId),
          userId,
          errorName: error?.name,
          errorMessage: error?.message,
        });
      }
    }),
  );
}

async function emitConversationToMembers(io, conversationId, extraUserIds = []) {
  try {
    const conv = await getConversationById(conversationId).catch(() => null);
    if (!conv) return;
    const memberIds = Array.isArray(conv.members)
      ? conv.members.map((m) => (m?._id ? m._id.toString() : m?.toString?.())).filter(Boolean)
      : [];
    const allUserIds = [
      ...new Set([...memberIds, ...(extraUserIds || []).map(String).filter(Boolean)]),
    ];
    return await emitConversationToUsers(io, conversationId, allUserIds);
  } catch (err) {
    logger.warn("chat.conversation_members_emit_failed", {
      conversationId: String(conversationId),
      error: err?.message,
    });
  }
}

function leaveUserFromConversationRoom(ioInstance, userId, conversationId) {
  const io = ioInstance || activeIOInstance;
  const uid = String(userId?._id || userId || "").trim();
  const room = getConversationRoom(conversationId);
  if (!io || !uid || !room) return;

  try {
    if (typeof io.in === "function" && typeof io.in(`user:${uid}`).socketsLeave === "function") {
      io.in(`user:${uid}`).socketsLeave(room);
    }
  } catch (_) {}

  if (io.sockets?.sockets) {
    const socketIds = pruneUserSockets(io, uid);
    for (const socketId of socketIds) {
      const sock =
        typeof io.sockets.sockets.get === "function"
          ? io.sockets.sockets.get(socketId)
          : io.sockets.sockets[socketId];
      if (sock) {
        try {
          sock.leave(room);
        } catch (_) {}
      }
    }
  }
}

async function emitUnreadCount(io, userId, conversationId) {
  const unreadMap = await getUnreadCountsForUser(userId);
  io.to(`user:${userId}`).emit("unread_count_updated", {
    conversationId,
    unreadCount: unreadMap[conversationId] || 0,
    unreadMap,
  });
}

async function getConversationMemberIds(conversation) {
  if (!conversation) return [];
  const memberIds = new Set(
    (conversation.members || []).map((m) =>
      m && m._id ? m._id.toString() : m ? m.toString() : "",
    ).filter(Boolean),
  );
  if (conversation.type === "department" && conversation.departmentId) {
    const deptId =
      conversation.departmentId._id?.toString?.() ||
      conversation.departmentId.toString?.();
    if (deptId) {
      try {
        const departmentUsers = await User.find(
          {
            isActive: true,
            $or: [
              { departmentId: deptId },
              { departmentIds: deptId },
            ],
          },
          "_id",
        ).lean();
        for (const u of departmentUsers) {
          if (u?._id) memberIds.add(u._id.toString());
        }
      } catch (_) {}
    }
  }
  if (conversation.type === "broadcast") {
    for (const p of conversation.broadcastPublisherIds || []) {
      const pId = p && p._id ? p._id.toString() : p ? p.toString() : "";
      if (pId) memberIds.add(pId);
    }
  }
  return Array.from(memberIds);
}

function getTypingKey(conversationId, userId) {
  return `${conversationId}:${userId}`;
}

function setTyping(io, conversationId, userId, memberIds = []) {
  const key = getTypingKey(conversationId, userId);
  typingState.set(key, Date.now());
  const existingTimer = typingTimeouts.get(key);
  if (existingTimer) {
    clearTimeout(existingTimer);
  }
  const timer = setTimeout(() => {
    typingState.delete(key);
    typingTimeouts.delete(key);
    let stopTarget = io.to(getConversationRoom(conversationId));
    for (const mId of memberIds) {
      if (mId && mId !== userId) {
        stopTarget = stopTarget.to(`user:${mId}`);
      }
    }
    stopTarget.emit("stop_typing", {
      conversationId,
      userId,
    });
  }, 3500);
  if (typeof timer.unref === "function") {
    timer.unref();
  }
  typingTimeouts.set(key, timer);
}

function clearTyping(conversationId, userId) {
  const key = getTypingKey(conversationId, userId);
  typingState.delete(key);
  const existingTimer = typingTimeouts.get(key);
  if (existingTimer) {
    clearTimeout(existingTimer);
  }
  typingTimeouts.delete(key);
}

function clearSocketTyping(socket, userId) {
  for (const room of socket.rooms || []) {
    if (typeof room !== "string" || !room.startsWith("conversation:")) {
      continue;
    }
    const conversationId = room.slice("conversation:".length);
    clearTyping(conversationId, userId);
    socket.to(room).emit("stop_typing", {
      conversationId,
      userId,
    });
  }
}

function initializeChatSocketServer(httpServer) {
  const socketCorsOrigin =
    corsOrigin === "*"
      ? true
      : Array.isArray(corsOrigin)
        ? corsOrigin
        : String(corsOrigin || "")
            .split(",")
            .map((entry) => entry.trim())
            .filter(Boolean);
  const io = new Server(httpServer, {
    // Base64 inline transfers (mobile -> desktop save/print) can exceed
    // the default Engine.IO limit (~1MB), which causes silent disconnect/ack timeouts.
    maxHttpBufferSize: SOCKET_MAX_PAYLOAD_BYTES,
    pingTimeout: 60000,
    pingInterval: 25000,
    connectTimeout: 45000,
    transports: ["websocket", "polling"],
    // Branches reach the server over VPN links: compress larger frames
    // (message lists, conversation snapshots, presence batches). Small frames
    // (typing, acks, pings) stay uncompressed so CPU and latency are unaffected.
    perMessageDeflate: {
      threshold: 1024,
      zlibDeflateOptions: { level: 4, memLevel: 7 },
      serverMaxWindowBits: 13,
      concurrencyLimit: 10,
    },
    httpCompression: { threshold: 1024 },
    cors: {
      origin: socketCorsOrigin,
      credentials: true,
    },
  });
  activeIOInstance = io;

  // On server restart, clear stale online flags from previous process lifetime.
  User.updateMany(
    {
      $or: [
        { isOnline: true },
        { presenceStatus: { $in: ["online", "idle", "meeting", "lunch"] } },
      ],
    },
    {
      $set: {
        isOnline: false,
        presenceStatus: "offline",
        lastSeen: new Date(),
      },
    },
  ).catch(() => {});

  const scheduleServerRemindersForUser = async (uid) => {
    const normalizedUid = String(uid || "").trim();
    if (!normalizedUid) return;
    const prevTimer = userReminderTimers.get(normalizedUid);
    if (prevTimer) {
      clearTimeout(prevTimer);
      userReminderTimers.delete(normalizedUid);
    }
    try {
      const u = await User.findById(normalizedUid, "messageReminders").lean();
      const list = Array.isArray(u?.messageReminders) ? u.messageReminders : [];
      const pending = list.filter((r) => !r.isNotified && r.remindAt);
      if (!pending.length) return;

      pending.sort(
        (a, b) =>
          new Date(a.remindAt).getTime() - new Date(b.remindAt).getTime(),
      );
      const nextItem = pending[0];
      const delayMs = Math.max(
        250,
        new Date(nextItem.remindAt).getTime() - Date.now(),
      );
      const cappedDelay = Math.min(delayMs, 2147483647);

      const timer = setTimeout(async () => {
        userReminderTimers.delete(normalizedUid);
        try {
          const freshUser = await User.findById(
            normalizedUid,
            "messageReminders",
          ).lean();
          const currentReminders = Array.isArray(freshUser?.messageReminders)
            ? freshUser.messageReminders
            : [];
          const now = Date.now();
          let changed = false;
          const dueItems = [];

          const updatedReminders = currentReminders.map((rem) => {
            if (!rem.isNotified && new Date(rem.remindAt).getTime() <= now) {
              changed = true;
              const notified = { ...rem, isNotified: true };
              dueItems.push(notified);
              return notified;
            }
            return rem;
          });

          if (changed) {
            await User.findByIdAndUpdate(normalizedUid, {
              $set: { messageReminders: updatedReminders },
            });
            io.to(`user:${normalizedUid}`).emit("reminders_updated", {
              reminders: updatedReminders,
              dueReminders: dueItems,
            });
            for (const due of dueItems) {
              const title = `⏰ تذكير برسالة من ${due.senderName || "محادثة"}`;
              const body = due.note
                ? `${due.note} — "${due.messagePreview || ""}"`
                : due.messagePreview || "لديك تذكير برسالة مجدولة";
              sendReminderPushNotifications({
                recipientUserIds: [normalizedUid],
                reminder: due,
                title,
                body,
              }).catch(() => {});
            }
          }
          await scheduleServerRemindersForUser(normalizedUid);
        } catch (_) {}
      }, cappedDelay);

      userReminderTimers.set(normalizedUid, timer);
    } catch (_) {}
  };

  // On server startup/restart, re-arm all pending message reminders across all users
  User.find(
    { messageReminders: { $elemMatch: { isNotified: { $ne: true } } } },
    "_id",
  )
    .lean()
    .then((usersWithReminders) => {
      for (const u of usersWithReminders || []) {
        if (u?._id) {
          scheduleServerRemindersForUser(u._id.toString()).catch(() => {});
        }
      }
    })
    .catch(() => {});

  const sweepInterval = setInterval(() => {
    for (const userId of [...userSockets.keys()]) {
      publishAggregatedPresence(io, userId).catch(() => {});
    }
  }, 25000);
  if (typeof sweepInterval.unref === "function") {
    sweepInterval.unref();
  }

  const reconcileInterval = setInterval(async () => {
    try {
      for (const userId of [...userSockets.keys()]) {
        pruneUserSockets(io, userId);
      }
      const activeSocketUserIds = [
        ...new Set([
          ...userSockets.keys(),
          ...pendingOfflineTimers.keys(),
        ]),
      ];
      const staleFilter = activeSocketUserIds.length
        ? { isOnline: true, _id: { $nin: activeSocketUserIds } }
        : { isOnline: true };
      const staleUsers = await User.find(staleFilter, "_id").lean();
      if (!staleUsers.length) {
        return;
      }
      const staleIds = staleUsers.map((entry) => entry._id.toString());
      await User.updateMany(
        { _id: { $in: staleIds } },
        {
          $set: {
            isOnline: false,
            presenceStatus: "offline",
            lastSeen: new Date(),
          },
        },
      );
      for (const userId of staleIds) {
        publishedPresenceState.delete(userId);
        emitPresence(io, userId, false, "offline", {
          lastSeen: new Date().toISOString(),
        });
      }
    } catch (error) {
      logger.warn("chat.presence.reconcile_failed", {
        errorName: error?.name,
        errorMessage: error?.message,
      });
    }
  }, 60000);
  if (typeof reconcileInterval.unref === "function") {
    reconcileInterval.unref();
  }

  async function disconnectOutdatedClients() {
    const [policies, exact] = await Promise.all([getVersionPolicies(), getExactVersionRules()]);
    if (policies.size === 0 && exact.size === 0) return;
    for (const socket of io.of("/").sockets.values()) {
      const block = await findVersionBlock(policies, socket.user?.versionClient, exact);
      if (!block) continue;
      const error = versionBlockError(block);
      socket.emit("app_update_required", error.details);
      socket.disconnect(true);
    }
  }

  let versionPolicyCheckInFlight = false;
  const versionPolicyInterval = setInterval(() => {
    if (versionPolicyCheckInFlight || io.of("/").sockets.size === 0) return;
    versionPolicyCheckInFlight = true;
    disconnectOutdatedClients().catch((error) => {
      logger.warn("chat.version_policy.check_failed", { message: error.message });
    }).finally(() => {
      versionPolicyCheckInFlight = false;
    });
  }, 10_000);
  versionPolicyInterval.unref();
  httpServer.once("close", () => clearInterval(versionPolicyInterval));

  io.use(async (socket, next) => {
    try {
      socket.user = await resolveSocketUser(socket);
      next();
    } catch (error) {
      if (error.statusCode === 426) error.data = error.details;
      next(error);
    }
  });

  io.on("connection", async (socket) => {
    const currentUser = socket.user;
    socket.join(`user:${currentUser.id}`);
    socket.join("lobby");
    if (currentUser.role === "admin" || currentUser.permissions?.canManageBackups === true) {
      socket.join("admin:backups");
    }
    const canViewMonitor =
      currentUser.permissions?.canViewSystemMonitor === true ||
      currentUser.role === "admin";
    const canManageUpdates = currentUser.permissions?.canManageUpdates === true;
    if (canViewMonitor) {
      if (socket.handshake?.auth?.monitorOnDemand !== true) {
        socket.join("admin:monitor");
      }
      socket.on("system_monitor_subscription", (enabled) => {
        if (enabled === true) socket.join("admin:monitor");
        if (enabled === false) socket.leave("admin:monitor");
      });
    }
    if (canViewMonitor || canManageUpdates) {
      socket.join("admin:updates");
    }
    registerUserSocket(currentUser.id, socket.id);
    const explicitDesktopPresence =
      currentUser.clientType === "desktop" &&
      socket.handshake?.auth?.explicitDesktopPresence === true;
    socketPresence.set(socket.id, explicitDesktopPresence ? "idle" : "online");
    socketClientType.set(socket.id, currentUser.clientType || "unknown");
    socket.on("presence:activity", async (payload = {}, ack) => {
      try {
        const requestedStatus =
          payload.status === "idle"
            ? "idle"
            : payload.status === "meeting"
              ? "meeting"
              : payload.status === "lunch"
                ? "lunch"
                : payload.status === "offline"
                  ? "offline"
                  : "online";

        if (!socket.connected) return;
        socketPresence.set(socket.id, requestedStatus);
        await publishAggregatedPresence(io, currentUser.id);

        recordSocketTelemetry(io, socket, "presence", 5, {
          path: "/socket/presence/activity",
          label: "🟢 نبضة تواجد وتفاعل مباشر",
          statusCode: 200,
        });
        socketAck(ack, {
          ok: true,
          success: true,
          data: { status: requestedStatus },
        });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    
    socket.on("disconnect", async () => {
      socketPresence.delete(socket.id);
      unregisterUserSocket(currentUser.id, socket.id);
      socketClientType.delete(socket.id);
      if (currentUser.clientType === "desktop" &&
          ![...(userSockets.get(currentUser.id) || [])].some(
            (id) => socketClientType.get(id) === "desktop",
          )) {
        printerCatalogByUser.delete(currentUser.id);
        desktopStorageByUser.delete(currentUser.id);
      }

      if (socket.deviceSessionId) {
        let hasOtherSocketForSession = false;
        for (const [id, s] of io.sockets.sockets.entries()) {
           if (s.id !== socket.id && s.deviceSessionId?.toString() === socket.deviceSessionId.toString()) {
              hasOtherSocketForSession = true;
              break;
           }
        }

        if (!hasOtherSocketForSession) {
          DeviceSession.updateOne(
            { _id: socket.deviceSessionId, socketId: socket.id },
            { $set: { isOnline: false, lastSeenAt: new Date() } },
          ).catch(e => logger.warn("Failed to update DeviceSession on disconnect", e));
        }
      }

      const remainingSockets = userSockets.get(currentUser.id);
      if (remainingSockets && remainingSockets.size > 0) {
        await publishAggregatedPresence(io, currentUser.id).catch((error) => {
          logger.warn("chat.presence.disconnect_publish_failed", { message: error.message });
        });
      } else {
        scheduleOfflineGracePublish(io, currentUser.id);
      }
    });

    try {
      const filter = {
        userId: currentUser.id,
        ipAddress: currentUser.ipAddress,
        clientType: currentUser.clientType || "unknown",
      };
      const update = {
        $set: {
          socketId: socket.id,
          isOnline: true,
          lastSeenAt: new Date(),
          deviceInfo: currentUser.deviceInfo || {},
        },
      };
      const session = await DeviceSession.findOneAndUpdate(filter, update, {
        new: true,
        upsert: true,
        setDefaultsOnInsert: true,
      });
      socket.deviceSessionId = session._id;
      if (!socket.connected) {
        await DeviceSession.updateOne(
          { _id: session._id, socketId: socket.id },
          { $set: { isOnline: false, lastSeenAt: new Date() } },
        );
        return;
      }
    } catch (e) {
      logger.warn("Failed to create or update DeviceSession", e);
    }

    try {
      await publishAggregatedPresence(io, currentUser.id);
      const pendingDeliveries = await markPendingDeliveriesForUser(currentUser);
      if (pendingDeliveries.length > 0) {
        const pendingConvIds = Array.from(
          new Set(pendingDeliveries.map((e) => e.conversationId).filter(Boolean)),
        );
        const pendingConvs = pendingConvIds.length
          ? await Conversation.find({ _id: { $in: pendingConvIds } })
              .select("_id members")
              .lean()
              .catch(() => [])
          : [];
        const convMembersMap = new Map(
          pendingConvs.map((c) => [c._id.toString(), c.members || []]),
        );
        for (const entry of pendingDeliveries) {
          let deliveryTarget = io.to(getConversationRoom(entry.conversationId));
          const members = convMembersMap.get(String(entry.conversationId));
          if (members) {
            for (const m of members) {
              const mId = m._id ? m._id.toString() : m.toString();
              deliveryTarget = deliveryTarget.to(`user:${mId}`);
            }
          }
          deliveryTarget.emit("message_delivered", entry);
        }
      }
      try {
        recordSocketTelemetry(io, socket, "connection", 6, {
          path: "/socket/connect",
          label: "🟢 تسجيل اتصال جهاز بالشبكة",
          statusCode: 200,
        });
      } catch (_) {}
    } catch (error) {
      socket.emit("socket_error", {
        message: error?.message || "Socket initialization failed.",
      });
    }
    socket.onAny(async (eventName) => {
      if (currentUser.clientType === "desktop" ||
          !["typing", "send_message"].includes(eventName)) {
        return;
      }
      try {
        await markActive(io, currentUser, socket.id);
      } catch (error) {
        logger.warn("chat.presence.touch_active_failed", {
          userId: currentUser?.id,
          errorName: error?.name,
          errorMessage: error?.message,
        });
      }
    });

    socket.on("join_conversation", async (payload = {}, ack) => {
      try {
        const conversation = await getConversationById(payload.conversationId);
        await assertConversationAccess(currentUser, conversation);

        const memberState = await getConversationState(currentUser.id, payload.conversationId);
        const isBlocked = (conversation.blockedMembers || []).some(
          (entry) => (entry._id ? entry._id.toString() : entry.toString()) === currentUser.id,
        ) || memberState?.membershipStatus === "blocked";
        const isRemoved = memberState?.membershipStatus === "removed" || memberState?.membershipStatus === "left";
        const isMemberInArray = (conversation.members || []).some(
          (entry) => (entry._id ? entry._id.toString() : entry.toString()) === currentUser.id,
        );
        const isActiveMember =
          (isMemberInArray || conversation.type === "department" || conversation.type === "broadcast") &&
          !isRemoved &&
          (memberState?.membershipStatus === "active" || !memberState?.membershipStatus);

        let deliveredMessageIds = [];
        if (isActiveMember && !isBlocked) {
          socket.join(getConversationRoom(payload.conversationId));
          deliveredMessageIds = await markConversationDelivered(
            currentUser,
            payload.conversationId,
          );
          if (deliveredMessageIds.length) {
            const allMemberIds = await getConversationMemberIds(conversation);
            let deliveryTarget = io.to(getConversationRoom(payload.conversationId));
            for (const mId of allMemberIds) {
              deliveryTarget = deliveryTarget.to(`user:${mId}`);
            }
            deliveryTarget.emit(
              "message_delivered",
              {
                conversationId: payload.conversationId,
                userId: currentUser.id,
                messageIds: deliveredMessageIds,
              },
            );
          }
        } else {
          socket.leave(getConversationRoom(payload.conversationId));
        }

        socketAck(ack, {
          ok: true,
          success: true,
          data: {
            conversationId: payload.conversationId,
            deliveredMessageIds,
            isReadOnly: !isActiveMember || isBlocked,
          },
        });
        recordSocketTelemetry(io, socket, "join_conversation", 8, {
          path: "/socket/chat/join",
          label: "💬 فتح واستعراض محادثة",
          statusCode: 200,
        });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    socket.on("leave_conversation", async (payload = {}, ack) => {
      try {
        socket.leave(getConversationRoom(payload.conversationId));
        clearTyping(payload.conversationId, currentUser.id);
        const conversation = await getConversationById(payload.conversationId);
        let stopTarget = socket.to(getConversationRoom(payload.conversationId));
        if (conversation) {
          const allMemberIds = await getConversationMemberIds(conversation);
          for (const mId of allMemberIds) {
            if (mId !== currentUser.id) {
              stopTarget = stopTarget.to(`user:${mId}`);
            }
          }
        }
        stopTarget.emit("stop_typing", {
          conversationId: payload.conversationId,
          userId: currentUser.id,
        });
        socketAck(ack, {
          ok: true,
          success: true,
          data: { conversationId: payload.conversationId },
        });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    socket.on("send_message", async (payload = {}, ack) => {
      try {
        clearTyping(payload.conversationId, currentUser.id);
        const conversationPre = await getConversationById(payload.conversationId);
        let stopTargetPre = socket.to(getConversationRoom(payload.conversationId));
        if (conversationPre) {
          const allMemberIdsPre = await getConversationMemberIds(conversationPre);
          for (const mId of allMemberIdsPre) {
            if (mId !== currentUser.id) {
              stopTargetPre = stopTargetPre.to(`user:${mId}`);
            }
          }
        }
        stopTargetPre.emit("stop_typing", {
          conversationId: payload.conversationId,
          userId: currentUser.id,
        });
        const result = await createMessage(currentUser, payload, null);
        if (result.alreadyExists) {
          socketAck(ack, {
            ok: true,
            success: true,
            data: {
              message: result.message,
              conversation: result.conversation,
            },
          });
          return;
        }

        const isScheduledFuture =
          result.message.isScheduled &&
          result.message.scheduledFor &&
          new Date(result.message.scheduledFor) > new Date();

        if (isScheduledFuture) {
          socketAck(ack, {
            ok: true,
            success: true,
            data: {
              message: result.message,
              conversation: result.conversation,
            },
          });
          return;
        }
        emitMessageToRecipients(io, {
          ...result.message,
          conversationType: result.conversation?.type,
        });
        const audienceIds = [
          ...new Set(
            (result.audienceUserIds || []).map((entry) => String(entry)),
          ),
        ];
        if (audienceIds.length > 0) {
          await emitConversationToUsers(
            io,
            result.message.conversationId,
            audienceIds,
          );
        }

        const countRecipients = [
          ...new Set(
            [
              ...(result.recipientUserIds || []),
              ...(result.message.deliveredTo || []).map(
                (entry) => entry.userId?.toString?.() || entry.userId,
              ),
            ].filter(Boolean),
          ),
        ];
        await Promise.all(
          countRecipients.map((userId) =>
            emitUnreadCount(io, userId, result.message.conversationId),
          ),
        );

        sendChatPushNotifications({
          recipientUserIds: result.recipientUserIds || [],
          conversation: result.conversation,
          message: result.message,
          senderName:
            currentUser.fullName || currentUser.username || "New message",
        }).catch((error) => {
          logger.error("chat.push.send_failed", {
            conversationId: String(result.message.conversationId),
            messageId: String(result.message.id),
            errorName: error?.name,
            errorMessage: error?.message,
          });
        });

        sendDismissPushNotification({
          userId: currentUser.id,
          conversationId: result.message.conversationId,
          throttle: true,
        }).catch(() => {});

        socketAck(ack, {
          ok: true,
          success: true,
          data: { message: result.message, conversation: result.conversation },
        });
        recordSocketTelemetry(io, socket, "send_message", 12, {
          path: "/socket/chat/send_message",
          label: "💬 إرسال رسالة شات",
          statusCode: 200,
        });
        return;
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    socket.on("typing", async (payload = {}, ack) => {
      try {
        if (!payload.conversationId) {
          socketAck(ack, { ok: false, success: false, error: "Missing conversationId" });
          return;
        }
        const conversation = await getConversationById(payload.conversationId);
        await assertConversationAccess(currentUser, conversation);

        const memberState = await getConversationState(currentUser.id, payload.conversationId);
        const isBlocked = (conversation?.blockedMembers || []).some(
          (m) => (m._id ? m._id.toString() : m.toString()) === currentUser.id,
        ) || memberState?.membershipStatus === "blocked";
        const isRemoved = memberState?.membershipStatus === "removed" || memberState?.membershipStatus === "left";

        if (isBlocked || isRemoved || conversation?.isActive === false) {
          socketAck(ack, { ok: false, success: false, error: "Not allowed" });
          return;
        }

        if (conversation.type === "broadcast") {
          const publisherIds = (conversation.broadcastPublisherIds || []).map((m) =>
            m._id ? m._id.toString() : m.toString(),
          );
          const isPublisher =
            publisherIds.includes(currentUser.id) ||
            currentUser.role === "admin" ||
            (conversation.createdBy && String(conversation.createdBy) === currentUser.id);
          if (!isPublisher) {
            socketAck(ack, { ok: false, success: false, error: "Not allowed" });
            return;
          }
        }

        const allMemberIds = await getConversationMemberIds(conversation);
        setTyping(io, payload.conversationId, currentUser.id, allMemberIds);
        let typingTarget = socket.to(getConversationRoom(payload.conversationId));
        for (const mId of allMemberIds) {
          if (mId !== currentUser.id) {
            typingTarget = typingTarget.to(`user:${mId}`);
          }
        }
        typingTarget.emit("typing", {
          conversationId: payload.conversationId,
          userId: currentUser.id,
          fullName: currentUser.fullName || currentUser.username || "User",
        });
        socketAck(ack, { ok: true, success: true });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    socket.on("stop_typing", async (payload = {}, ack) => {
      try {
        if (!payload.conversationId) {
          socketAck(ack, { ok: true, success: true });
          return;
        }
        clearTyping(payload.conversationId, currentUser.id);
        const conversation = await getConversationById(payload.conversationId);
        let stopTarget = socket.to(getConversationRoom(payload.conversationId));
        if (conversation) {
          const allMemberIds = await getConversationMemberIds(conversation);
          for (const mId of allMemberIds) {
            if (mId !== currentUser.id) {
              stopTarget = stopTarget.to(`user:${mId}`);
            }
          }
        }
        stopTarget.emit("stop_typing", {
          conversationId: payload.conversationId,
          userId: currentUser.id,
        });
        socketAck(ack, { ok: true, success: true });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    socket.on("message_seen", async (payload = {}, ack) => {
      try {
        const messageIds = await markConversationSeen(
          currentUser,
          payload.conversationId,
        );
        if (messageIds.length > 0) {
          const conversation = await getConversationById(payload.conversationId);
          const allMemberIds = await getConversationMemberIds(conversation);
          let seenTarget = io.to(getConversationRoom(payload.conversationId));
          for (const mId of allMemberIds) {
            seenTarget = seenTarget.to(`user:${mId}`);
          }
          seenTarget.emit("message_seen", {
            conversationId: payload.conversationId,
            userId: currentUser.id,
            messageIds,
          });
          sendDismissPushNotification({
            userId: currentUser.id,
            conversationId: payload.conversationId,
          }).catch(() => {});
        }
        await emitUnreadCount(io, currentUser.id, payload.conversationId);
        socketAck(ack, {
          ok: true,
          success: true,
          data: { messageIds },
        });
        recordSocketTelemetry(io, socket, "message_seen", 6, {
          path: "/socket/chat/seen",
          label: "✔️ تأكيد قراءة واستلام رسائل",
          statusCode: 200,
        });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    socket.on("presence:get", async (payload = {}, ack) => {
      try {
        const presence = await getUserPresence(currentUser, payload.userId);
        socketAck(ack, { ok: true, success: true, data: { presence } });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    socket.on("printers:update", (payload = {}, ack) => {
      if (socketClientType.get(socket.id) !== "desktop") {
        socketAck(ack, {
          ok: false,
          success: false,
          error: "Only desktop clients can publish printers.",
        });
        return;
      }

      const rawPrinters = Array.isArray(payload.printers)
        ? payload.printers
        : [];
      const printers = [
        ...new Set(rawPrinters.map((entry) => String(entry || "").trim())),
      ]
        .filter(Boolean)
        .slice(0, 50);
      const defaultPrinter =
        String(payload.defaultPrinter || "").trim() || null;
      const catalog = {
        printers,
        defaultPrinter,
        updatedAt: new Date().toISOString(),
      };
      printerCatalogByUser.set(currentUser.id, catalog);
      io.to(`user:${currentUser.id}`).emit("printers_catalog_updated", catalog);
      socketAck(ack, { ok: true, success: true, data: catalog });
    });

    socket.on("printers:get", (payload = {}, ack) => {
      const desktopSocketIds = getDesktopSocketIds(io, currentUser.id);
      for (const desktopSocketId of desktopSocketIds) {
        io.to(desktopSocketId).emit("printers_catalog_refresh_requested", {
          requestedByUserId: currentUser.id,
          at: new Date().toISOString(),
        });
      }
      const catalog = printerCatalogByUser.get(currentUser.id) || {
        printers: [],
        defaultPrinter: null,
        updatedAt: null,
      };
      socketAck(ack, {
        ok: true,
        success: true,
        data: {
          ...catalog,
          hasDesktop: desktopSocketIds.length > 0,
        },
      });
    });

    socket.on("desktop_storage:update", (payload = {}, ack) => {
      if (socketClientType.get(socket.id) !== "desktop") {
        socketAck(ack, {
          ok: false,
          success: false,
          error: "Only desktop clients can publish desktop storage settings.",
        });
        return;
      }

      const autoSaveAfterScan = payload.autoSaveAfterScan === true;
      const storage = {
        autoSaveAfterScan,
        updatedAt: new Date().toISOString(),
      };
      desktopStorageByUser.set(currentUser.id, storage);
      io.to(`user:${currentUser.id}`).emit("desktop_storage_updated", storage);
      socketAck(ack, { ok: true, success: true, data: storage });
    });

    socket.on("desktop_storage:get", (payload = {}, ack) => {
      const storage = desktopStorageByUser.get(currentUser.id) || {
        autoSaveAfterScan: false,
        updatedAt: null,
      };
      socketAck(ack, {
        ok: true,
        success: true,
        data: {
          ...storage,
          hasDesktop: getDesktopSocketIds(io, currentUser.id).length > 0,
        },
      });
    });

    socket.on("clipboard:sync", (payload = {}, ack) => {
      const rawText = String(payload.text || "").trim();
      if (!rawText) {
        socketAck(ack, {
          ok: false,
          success: false,
          error: "النص المراد مزامنته فارغ.",
        });
        return;
      }
      if (rawText.length > 50000) {
        socketAck(ack, {
          ok: false,
          success: false,
          error: "حجم النص يتجاوز الحد المسموح به للحافظة الفورية.",
        });
        return;
      }

      const sourceClientType =
        socketClientType.get(socket.id) ||
        currentUser.clientType ||
        normalizeClientType(payload.sourceClientType);
      const fallbackDeviceName =
        sourceClientType === "desktop"
          ? "كمبيوتر المكتب Windows"
          : sourceClientType === "mobile"
            ? "هاتف الموبايل"
            : "جهاز متصل";
      const sourceDeviceName =
        String(payload.sourceDeviceName || "")
          .trim()
          .slice(0, 120) || fallbackDeviceName;

      const clipItem = {
        id: `clip_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`,
        text: rawText,
        sourceClientType,
        sourceDeviceName,
        sourceDeviceUid: currentUser.deviceUid || null,
        autoCopy: payload.autoCopy !== false,
        createdAt: new Date().toISOString(),
      };

      const existingHistory = clipboardHistoryByUser.get(currentUser.id) || [];
      const filteredHistory = existingHistory.filter(
        (entry) => entry && entry.text !== rawText,
      );
      const updatedHistory = [clipItem, ...filteredHistory].slice(0, 20);
      clipboardHistoryByUser.set(currentUser.id, updatedHistory);

      // Emit to all OTHER sockets of the same user so they copy it immediately
      recordSocketTelemetry(io, socket, "clipboard_sync", 8, {
        path: "/socket/clipboard/sync",
        label: "📋 مزامنة الحافظة الفورية",
        statusCode: 200,
      });
      socket.to(`user:${currentUser.id}`).emit("clipboard_synced", clipItem);
      // Emit updated history to all sockets of the user
      io.to(`user:${currentUser.id}`).emit("clipboard_history_updated", {
        history: updatedHistory,
        latestItem: clipItem,
      });

      const deliveryCtx = getUserDeliveryContext(io, currentUser.id);
      socketAck(ack, {
        ok: true,
        success: true,
        data: {
          item: clipItem,
          history: updatedHistory,
          hasDesktop: deliveryCtx.hasDesktop,
          hasMobile: deliveryCtx.hasMobile,
        },
      });
    });

    socket.on("clipboard:get_history", (payload = {}, ack) => {
      const history = clipboardHistoryByUser.get(currentUser.id) || [];
      const deliveryCtx = getUserDeliveryContext(io, currentUser.id);
      socketAck(ack, {
        ok: true,
        success: true,
        data: {
          history,
          hasDesktop: deliveryCtx.hasDesktop,
          hasMobile: deliveryCtx.hasMobile,
        },
      });
    });

    socket.on("clipboard:clear_history", (payload = {}, ack) => {
      clipboardHistoryByUser.delete(currentUser.id);
      io.to(`user:${currentUser.id}`).emit("clipboard_history_updated", {
        history: [],
        latestItem: null,
      });
      socketAck(ack, {
        ok: true,
        success: true,
        data: { history: [] },
      });
    });

    // ── Quick Replies Cross-Device Sync (Mobile ⇄ Desktop) ─────────────────
    socket.on("quick_replies:get", async (_payload = {}, ack) => {
      try {
        const userDoc = await User.findById(currentUser.id, "quickReplies").lean();
        socketAck(ack, {
          ok: true,
          success: true,
          data: { quickReplies: userDoc?.quickReplies || [] },
        });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    socket.on("quick_replies:sync", async (payload = {}, ack) => {
      try {
        const rawList = Array.isArray(payload.quickReplies)
          ? payload.quickReplies
          : [];
        const sanitized = rawList
          .filter((item) => item && typeof item === "object")
          .slice(0, 150)
          .map((item) => ({
            id: String(item.id || `qr_${Date.now()}`).trim().slice(0, 80),
            shortcut: String(item.shortcut || "رد").trim().slice(0, 60),
            title: String(item.title || "رد سريع").trim().slice(0, 120),
            content: String(item.content || "").trim().slice(0, 4000),
            category: String(item.category || "عام").trim().slice(0, 60),
          }))
          .filter((item) => item.content.length > 0);

        await User.findByIdAndUpdate(currentUser.id, {
          $set: { quickReplies: sanitized },
        });

        io.to(`user:${currentUser.id}`).emit("quick_replies_updated", {
          quickReplies: sanitized,
          updatedAt: new Date().toISOString(),
        });

        socketAck(ack, {
          ok: true,
          success: true,
          data: { quickReplies: sanitized },
        });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    // ── Message Reminders Cross-Device Sync + Server Push ──────────────────
    // Ensure server timer is armed when user connects
    scheduleServerRemindersForUser(currentUser.id).catch(() => {});

    socket.on("reminders:get", async (_payload = {}, ack) => {
      try {
        const userDoc = await User.findById(
          currentUser.id,
          "messageReminders",
        ).lean();
        const userReminders = (userDoc?.messageReminders || [])
          .filter((item) => !item.userId || String(item.userId) === String(currentUser.id))
          .map((item) => ({
            ...item,
            userId: String(currentUser.id),
          }));
        socketAck(ack, {
          ok: true,
          success: true,
          data: { reminders: userReminders },
        });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    socket.on("reminders:sync", async (payload = {}, ack) => {
      try {
        const rawList = Array.isArray(payload.reminders) ? payload.reminders : [];
        const sanitized = rawList
          .filter((item) => item && typeof item === "object")
          .slice(0, 200)
          .map((item) => ({
            id: String(item.id || `rem_${Date.now()}`).trim().slice(0, 80),
            userId: String(currentUser.id),
            conversationId: String(item.conversationId || "").trim().slice(0, 80),
            conversationTitle: String(item.conversationTitle || "")
              .trim()
              .slice(0, 160),
            messageId: String(item.messageId || "").trim().slice(0, 80),
            senderName: String(item.senderName || "").trim().slice(0, 120),
            messagePreview: String(item.messagePreview || "")
              .trim()
              .slice(0, 1000),
            remindAt: item.remindAt ? new Date(item.remindAt) : new Date(),
            createdAt: item.createdAt ? new Date(item.createdAt) : new Date(),
            note: String(item.note || "").trim().slice(0, 500),
            isNotified: item.isNotified === true,
          }))
          .filter((item) => item.id && item.messageId);

        await User.findByIdAndUpdate(currentUser.id, {
          $set: { messageReminders: sanitized },
        });

        io.to(`user:${currentUser.id}`).emit("reminders_updated", {
          reminders: sanitized,
          updatedAt: new Date().toISOString(),
        });

        await scheduleServerRemindersForUser(currentUser.id);

        socketAck(ack, {
          ok: true,
          success: true,
          data: { reminders: sanitized },
        });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    // ── Workspace Tasks / Docs Cross-Device Sync (Mobile ⇄ Desktop) ────────
    socket.on("workspace:get_docs", async (_payload = {}, ack) => {
      try {
        const userDoc = await User.findById(currentUser.id, "workspaceDocs").lean();
        socketAck(ack, {
          ok: true,
          success: true,
          data: { docs: userDoc?.workspaceDocs || [] },
        });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    socket.on("workspace:sync_docs", async (payload = {}, ack) => {
      try {
        const docs = Array.isArray(payload.docs)
          ? payload.docs.slice(0, 300)
          : [];
        await User.findByIdAndUpdate(currentUser.id, {
          $set: { workspaceDocs: docs },
        });

        io.to(`user:${currentUser.id}`).emit("workspace_docs_updated", {
          docs,
          updatedAt: new Date().toISOString(),
        });

        socketAck(ack, {
          ok: true,
          success: true,
          data: { docs },
        });
      } catch (error) {
        socketAck(ack, { ok: false, success: false, error: error.message });
      }
    });

    socket.on("print_request", (payload = {}, ack) => {
      const allDesktopSocketIds = [
        ...pruneUserSockets(io, currentUser.id),
      ].filter(
        (socketId) =>
          socketClientType.get(socketId) === "desktop" &&
          (socketPresence.get(socketId) || "online") !== "offline",
      );

      if (!allDesktopSocketIds.length) {
        socketAck(ack, {
          ok: false,
          success: false,
          error: "Desktop app is not connected for this account.",
        });
        return;
      }

      const inlineFileBase64 = String(payload.inlineFileBase64 || "").trim();
      const downloadUrl = String(payload.downloadUrl || "").trim();
      const requestAuthToken = String(payload.requestAuthToken || "").trim();
      if (!inlineFileBase64 && !downloadUrl) {
        socketAck(ack, {
          ok: false,
          success: false,
          error: "downloadUrl or inlineFileBase64 is required.",
        });
        return;
      }

      const fileName =
        String(payload.fileName || "")
          .trim()
          .slice(0, 255) || "print_file";
      const mimeType =
        String(payload.mimeType || "")
          .trim()
          .slice(0, 120) || null;
      const preferredPrinterName =
        String(payload.preferredPrinterName || "")
          .trim()
          .slice(0, 120) || null;
      const source = String(payload.source || "unknown")
        .trim()
        .slice(0, 40);

      // clientRequestId mapping and validation
      const clientRequestId = String(payload.clientRequestId || "").trim();
      let jobId = null;
      let existingJob = null;

      if (clientRequestId) {
        jobId = printJobStore.getJobIdForRequest(clientRequestId);
        if (jobId) {
          existingJob = printJobStore.getJob(jobId);
        }
      }

      // Backward compatibility fallback for clientRequestId
      const effectiveClientRequestId =
        clientRequestId ||
        `fallback-req-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;

      if (existingJob) {
        // If job is already forwarded, processing or submitted, do NOT reprint
        if (
          ["forwarded", "processing", "submitted"].includes(existingJob.state)
        ) {
          logger.info("event=print_job_duplicate_ignored", {
            jobId,
            clientRequestId: effectiveClientRequestId,
            reason: `already_${existingJob.state}`,
          });
          socketAck(ack, {
            ok: true,
            success: true,
            data: {
              jobId,
              status:
                existingJob.state === "submitted"
                  ? "completed"
                  : existingJob.state,
              executionState: existingJob.state,
            },
          });
          return;
        }

        // If it was failed, retry allows transitioning failed -> processing
        if (existingJob.state === "failed") {
          try {
            printJobStore.validateAndTransition(jobId, "processing");
          } catch (err) {
            socketAck(ack, { ok: false, success: false, error: err.message });
            return;
          }
        }
      } else {
        // Create new job
        jobId = `${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
        if (clientRequestId) {
          printJobStore.registerRequest(clientRequestId, jobId);
        }
        const printJob = {
          jobId,
          clientRequestId: effectiveClientRequestId,
          requestedByUserId: currentUser.id,
          requestedByName:
            currentUser.fullName || currentUser.username || "User",
          fileName,
          mimeType,
          downloadUrl: downloadUrl || null,
          inlineFileBase64: inlineFileBase64 || null,
          requestAuthToken: requestAuthToken || null,
          preferredPrinterName,
          source,
          createdAt: new Date().toISOString(),
        };
        printJobStore.createJob(jobId, printJob);
      }

      const printJob = printJobStore.getJob(jobId).payload;

      // Update state to forwarded
      try {
        printJobStore.validateAndTransition(jobId, "forwarded");
      } catch (err) {
        socketAck(ack, { ok: false, success: false, error: err.message });
        return;
      }

      // Explicit target check
      let targetDesktopSocketId = null;
      const explicitTarget =
        payload.targetDesktopId ||
        payload.deviceId ||
        payload.targetDesktopSocketId;
      if (explicitTarget && allDesktopSocketIds.includes(explicitTarget)) {
        targetDesktopSocketId = explicitTarget;
      } else {
        targetDesktopSocketId =
          allDesktopSocketIds[allDesktopSocketIds.length - 1]; // last connected
      }

      logger.info("event=print_job_received", {
        jobId,
        clientRequestId: effectiveClientRequestId,
        socketInstanceId: socket.id,
        targetDesktopSocketId,
        availableDesktopSocketCount: allDesktopSocketIds.length,
      });

      recordSocketTelemetry(io, socket, "print_request", 15, {
        path: "/socket/printers/print_request",
        label: "🖨️ أمر طباعة مستند",
        statusCode: 200,
      });
      printJobOwnerById.set(jobId, currentUser.id);
      io.to(targetDesktopSocketId).emit("print_job_requested", printJob);

      socketAck(ack, {
        ok: true,
        success: true,
        data: { jobId, status: "forwarded", executionState: "forwarded" },
      });
    });

    socket.on("print_job_status_update", (payload = {}, ack) => {
      const jobId = String(payload.jobId || "").trim();
      const status = String(payload.status || "").trim();
      const printExecutionId = String(payload.printExecutionId || "").trim();
      const errorCode = String(payload.errorCode || "").trim();
      const errorMessage = String(payload.errorMessage || "").trim();

      const jobRecord = printJobStore.getJob(jobId);
      if (jobRecord) {
        try {
          printJobStore.validateAndTransition(jobId, status);
        } catch (err) {
          logger.warn(
            "chat.socket.print_job_status_update.invalid_transition",
            {
              jobId,
              status,
              error: err.message,
            },
          );
          socketAck(ack, { ok: false, success: false, error: err.message });
          return;
        }
      }

      const ownerUserId = printJobOwnerById.get(jobId) || currentUser.id;
      io.to(`user:${ownerUserId}`).emit("print_job_status", {
        jobId,
        status: status === "submitted" ? "completed" : status,
        executionState: status,
        printExecutionId: printExecutionId || null,
        desktopSocketId: socket.id,
        updatedAt: new Date().toISOString(),
        errorCode: errorCode || null,
        errorMessage: errorMessage || null,
      });

      socketAck(ack, { ok: true, success: true });
    });

    socket.on("print_job_result", (payload = {}, ack) => {
      const jobId = String(payload.jobId || "").trim();
      const success = payload.success === true;
      const status = success ? "submitted" : "failed";
      const printExecutionId = String(payload.printExecutionId || "").trim();
      const errorCode = String(payload.errorCode || "").trim();
      const errorMessage = String(
        payload.errorMessage || payload.message || "",
      ).trim();

      const jobRecord = printJobStore.getJob(jobId);
      if (jobRecord) {
        try {
          printJobStore.validateAndTransition(jobId, status);
        } catch (err) {
          logger.warn("chat.socket.print_job_result.invalid_transition", {
            jobId,
            status,
            error: err.message,
          });
          socketAck(ack, { ok: false, success: false, error: err.message });
          return;
        }
      }

      const ownerUserId = printJobOwnerById.get(jobId) || currentUser.id;
      if (jobId && success) {
        printJobOwnerById.delete(jobId);
      }

      const resultPayload = {
        jobId: jobId || null,
        success,
        status: success ? "completed" : "failed", // Return completed externally for backward compatibility
        executionState: success ? "submitted" : "failed",
        printExecutionId: printExecutionId || null,
        desktopSocketId: socket.id,
        updatedAt: new Date().toISOString(),
        errorCode: errorCode || null,
        errorMessage: errorMessage || null,
      };

      io.to(`user:${ownerUserId}`).emit("print_job_status", resultPayload);
      socketAck(ack, { ok: true, success: true, data: resultPayload });
    });

    socket.on("file_save_request", async (payload = {}, ack) => {
      let targetUserId = String(payload.targetUserId || "").trim();
      if (!targetUserId) {
        targetUserId = currentUser.id;
      }
      if (targetUserId !== currentUser.id) {
        const targetUser = await User.findById(
          targetUserId,
          "branchCode role isActive",
        ).lean();
        const sameBranch =
          targetUser &&
          targetUser.isActive !== false &&
          String(targetUser.branchCode || "")
            .trim()
            .toLowerCase() ===
            String(currentUser.branchCode || "")
              .trim()
              .toLowerCase();
        if (!sameBranch && currentUser.role !== "admin") {
          socketAck(ack, {
            ok: false,
            success: false,
            error: "Target desktop is not available for this account.",
          });
          return;
        }
      }

      const desktopSocketIds = getDesktopSocketIds(io, targetUserId);
      if (!desktopSocketIds.length) {
        socketAck(ack, {
          ok: false,
          success: false,
          error: "Desktop app is not connected for the selected target.",
        });
        return;
      }

      const transferId = String(payload.transferId || "").trim();
      let inlineFileBase64 = String(payload.inlineFileBase64 || "").trim();
      let downloadUrl = String(payload.downloadUrl || "").trim();
      let fileName =
        String(payload.fileName || "")
          .trim()
          .slice(0, 255) || "file";
      let mimeType =
        String(payload.mimeType || "")
          .trim()
          .slice(0, 120) || null;
      let fileSize = Number(payload.fileSize || 0);
      let transferMeta = null;

      if (transferId) {
        try {
          transferMeta = await getChatTransferForUser(currentUser, transferId);
          downloadUrl = `/api/chat/transfers/${transferMeta.id}/download`;
          fileName = transferMeta.fileName || fileName;
          mimeType = transferMeta.mimeType || mimeType;
          fileSize = Number(transferMeta.fileSize || fileSize || 0);
        } catch (error) {
          socketAck(ack, {
            ok: false,
            success: false,
            error: error.message || "Transfer not found.",
          });
          return;
        }
      }

      // Only inline if the file is tiny (<= 64KB). For anything larger, keep downloadUrl so clients download via HTTP stream.
      const shouldInline =
        !inlineFileBase64 &&
        transferMeta &&
        Number(transferMeta.fileSize || 0) > 0 &&
        Number(transferMeta.fileSize || 0) <= 64 * 1024;
      if (shouldInline) {
        const inlinePayload = await buildInlineTransferPayload(
          transferMeta,
          currentUser.role,
        );
        if (inlinePayload) {
          inlineFileBase64 = inlinePayload;
          downloadUrl = "";
        }
      }

      if (!inlineFileBase64 && !downloadUrl && !transferId) {
        socketAck(ack, {
          ok: false,
          success: false,
          error: "transferId, downloadUrl or inlineFileBase64 is required.",
        });
        return;
      }

      const source = String(payload.source || "unknown")
        .trim()
        .slice(0, 40);
      if (inlineFileBase64) {
        const inlineBytes = Buffer.byteLength(inlineFileBase64, "base64");
        const allowedBytes = maxTransferBytesForRole(currentUser.role);
        if (inlineBytes > allowedBytes) {
          socketAck(ack, {
            ok: false,
            success: false,
            error:
              currentUser.role === "admin"
                ? "حجم الملف يتجاوز 200 ميجا."
                : "حجم الملف يتجاوز 30 ميجا لحسابك.",
          });
          return;
        }
      }
      const jobId = `${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;

      const saveJob = {
        jobId,
        requestedByUserId: currentUser.id,
        targetUserId,
        requestedByName: currentUser.fullName || currentUser.username || "User",
        fileName,
        mimeType,
        fileSize,
        transferId: transferMeta?.id || transferId || null,
        downloadUrl: downloadUrl || null,
        inlineFileBase64: inlineFileBase64 || null,
        source,
        createdAt: new Date().toISOString(),
      };

      saveJobOwnerById.set(jobId, currentUser.id);
      for (const desktopSocketId of desktopSocketIds) {
        io.to(desktopSocketId).emit("file_save_requested", saveJob);
      }

      socketAck(ack, {
        ok: true,
        success: true,
        data: { jobId, forwardedTo: desktopSocketIds.length },
      });
      recordSocketTelemetry(io, socket, "file_save_request", 15, {
        path: "/socket/files/save",
        label: "📁 إرسال ملف للكمبيوتر",
        statusCode: 200,
      });
    });

    socket.on("file_receive_request", async (payload = {}, ack) => {
      const mobileSocketIds = getMobileSocketIds(io, currentUser.id);
      if (!mobileSocketIds.length) {
        socketAck(ack, {
          ok: false,
          success: false,
          error: "Mobile app is not connected for this account.",
        });
        return;
      }

      const transferId = String(payload.transferId || "").trim();
      const inlineFileBase64 = String(payload.inlineFileBase64 || "").trim();
      let downloadUrl = String(payload.downloadUrl || "").trim();
      let fileName =
        String(payload.fileName || "")
          .trim()
          .slice(0, 255) || "file";
      let mimeType =
        String(payload.mimeType || "")
          .trim()
          .slice(0, 120) || null;
      let fileSize = Number(payload.fileSize || 0);
      let transferMeta = null;

      if (transferId) {
        try {
          transferMeta = await getChatTransferForUser(currentUser, transferId);
          downloadUrl = `/api/chat/transfers/${transferMeta.id}/download`;
          fileName = transferMeta.fileName || fileName;
          mimeType = transferMeta.mimeType || mimeType;
          fileSize = Number(transferMeta.fileSize || fileSize || 0);
        } catch (error) {
          socketAck(ack, {
            ok: false,
            success: false,
            error: error.message || "Transfer not found.",
          });
          return;
        }
      }

      if (!inlineFileBase64 && !downloadUrl && !transferId) {
        socketAck(ack, {
          ok: false,
          success: false,
          error: "transferId, downloadUrl or inlineFileBase64 is required.",
        });
        return;
      }

      const source = String(payload.source || "unknown")
        .trim()
        .slice(0, 40);
      if (inlineFileBase64) {
        const inlineBytes = Buffer.byteLength(inlineFileBase64, "base64");
        const allowedBytes = maxTransferBytesForRole(currentUser.role);
        if (inlineBytes > allowedBytes) {
          socketAck(ack, {
            ok: false,
            success: false,
            error:
              currentUser.role === "admin"
                ? "حجم الملف يتجاوز 200 ميجا."
                : "حجم الملف يتجاوز 30 ميجا لحسابك.",
          });
          return;
        }
      }
      const jobId = `${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;

      const receiveJob = {
        jobId,
        requestedByUserId: currentUser.id,
        requestedByName: currentUser.fullName || currentUser.username || "User",
        fileName,
        mimeType,
        fileSize,
        transferId: transferMeta?.id || transferId || null,
        downloadUrl: downloadUrl || null,
        inlineFileBase64: inlineFileBase64 || null,
        source,
        createdAt: new Date().toISOString(),
      };

      receiveJobOwnerById.set(jobId, currentUser.id);
      for (const mobileSocketId of mobileSocketIds) {
        io.to(mobileSocketId).emit("file_receive_requested", receiveJob);
      }

      socketAck(ack, {
        ok: true,
        success: true,
        data: { jobId, forwardedTo: mobileSocketIds.length },
      });
      recordSocketTelemetry(io, socket, "file_receive_request", 15, {
        path: "/socket/files/receive",
        label: "📥 استقبال ملف على الموبايل",
        statusCode: 200,
      });
    });

    socket.on("file_save_progress", (payload = {}, ack) => {
      const jobId = String(payload.jobId || "").trim();
      const ownerUserId = saveJobOwnerById.get(jobId) || currentUser.id;
      const resultPayload = {
        jobId: jobId || null,
        stage: String(payload.stage || "unknown").trim() || "unknown",
        progress: Number(payload.progress || 0),
        message: String(payload.message || "").trim() || null,
        savedPath: String(payload.savedPath || "").trim() || null,
        byClientType: socketClientType.get(socket.id) || "unknown",
        at: new Date().toISOString(),
      };
      io.to(`user:${ownerUserId}`).emit("file_save_progress", resultPayload);
      socketAck(ack, { ok: true, success: true, data: resultPayload });
    });

    socket.on("file_receive_progress", (payload = {}, ack) => {
      const jobId = String(payload.jobId || "").trim();
      const ownerUserId = receiveJobOwnerById.get(jobId) || currentUser.id;
      const resultPayload = {
        jobId: jobId || null,
        stage: String(payload.stage || "unknown").trim() || "unknown",
        progress: Number(payload.progress || 0),
        message: String(payload.message || "").trim() || null,
        savedPath: String(payload.savedPath || "").trim() || null,
        byClientType: socketClientType.get(socket.id) || "unknown",
        at: new Date().toISOString(),
      };
      io.to(`user:${ownerUserId}`).emit("file_receive_progress", resultPayload);
      socketAck(ack, { ok: true, success: true, data: resultPayload });
    });

    socket.on("file_save_result", (payload = {}, ack) => {
      const jobId = String(payload.jobId || "").trim();
      const ownerUserId = saveJobOwnerById.get(jobId) || currentUser.id;
      if (jobId) {
        saveJobOwnerById.delete(jobId);
      }
      const resultPayload = {
        jobId: jobId || null,
        success: payload.success === true,
        message:
          String(payload.message || "").trim() ||
          (payload.success === true ? "File saved." : "File save failed."),
        savedPath: String(payload.savedPath || "").trim() || null,
        byClientType: socketClientType.get(socket.id) || "unknown",
        at: new Date().toISOString(),
      };
      io.to(`user:${ownerUserId}`).emit("file_save_status", resultPayload);
      socketAck(ack, { ok: true, success: true, data: resultPayload });
    });

    socket.on("file_receive_result", (payload = {}, ack) => {
      const jobId = String(payload.jobId || "").trim();
      const ownerUserId = receiveJobOwnerById.get(jobId) || currentUser.id;
      if (jobId) {
        receiveJobOwnerById.delete(jobId);
      }
      const resultPayload = {
        jobId: jobId || null,
        success: payload.success === true,
        message:
          String(payload.message || "").trim() ||
          (payload.success === true
            ? "File saved on mobile."
            : "Mobile save failed."),
        savedPath: String(payload.savedPath || "").trim() || null,
        byClientType: socketClientType.get(socket.id) || "unknown",
        at: new Date().toISOString(),
      };
      io.to(`user:${ownerUserId}`).emit("file_receive_status", resultPayload);
      socketAck(ack, { ok: true, success: true, data: resultPayload });
    });

    socket.on("disconnecting", () => {
      clearSocketTyping(socket, currentUser.id);
    });

    socket.on("report_client_error", async (payload = {}, ack) => {
      try {
        const ClientError = require("../../models/client-error.model");
        const err = new ClientError({
          userId: currentUser.id,
          sessionId: socket.deviceSessionId,
          clientType: currentUser.clientType || "unknown",
          source: String(payload.source || "app").slice(0, 100),
          errorMessage: String(payload.errorMessage || "Unknown error").slice(0, 5000),
          errorContext: payload.errorContext || {},
          stackTrace: payload.stackTrace ? String(payload.stackTrace).slice(0, 15000) : null,
        });
        await err.save();
        if (ack) socketAck(ack, { ok: true, success: true });
      } catch (e) {
        logger.warn("Failed to report client error", e);
        if (ack) socketAck(ack, { ok: false, success: false });
      }
    });


  });

  return io;
}

function getLiveSocketMetrics() {
  const io = activeIOInstance;
  let liveSocketCount = 0;
  if (io?.sockets?.sockets) {
    if (typeof io.sockets.sockets.size === "number") {
      liveSocketCount = io.sockets.sockets.size;
    } else if (typeof io.sockets.sockets === "object") {
      liveSocketCount = Object.keys(io.sockets.sockets).length;
    }
  } else {
    for (const sockets of userSockets.values()) {
      liveSocketCount += sockets.size;
    }
  }

  const liveUserCount = userSockets.size;

  return {
    liveSocketCount,
    liveUserCount,
    isSocketConnected(socketId) {
      if (!socketId) return false;
      return hasLiveSocketId(io, String(socketId));
    },
    isUserOnline(userId) {
      if (!userId) return false;
      const uid = String(userId._id || userId);
      const sockets = userSockets.get(uid);
      if (!sockets || !sockets.size) return false;
      if (!io) return sockets.size > 0;
      for (const sId of sockets) {
        if (hasLiveSocketId(io, sId)) return true;
      }
      return false;
    },
  };
}

function getUserConnectedSocketsSnapshot(userId) {
  const io = activeIOInstance;
  const uid = String(userId?._id || userId || "").trim();
  if (!uid || !io?.sockets?.sockets) {
    return [];
  }
  const socketIds = pruneUserSockets(io, uid);
  const result = [];
  for (const socketId of socketIds) {
    const sock =
      typeof io.sockets.sockets.get === "function"
        ? io.sockets.sockets.get(socketId)
        : io.sockets.sockets[socketId];
    if (!sock) continue;
    result.push({
      socketId,
      deviceUid: sock.user?.deviceUid || null,
      clientType:
        sock.user?.clientType || socketClientType.get(socketId) || "unknown",
      ipAddress: sock.user?.ipAddress || null,
      deviceInfo: sock.user?.deviceInfo || {},
      presenceStatus: socketPresence.get(socketId) || "online",
    });
  }
  return result;
}

function forceLogoutUserDevices(
  ioInstance,
  userId,
  { targetDeviceUid = null, excludeDeviceUid = null, reason = "session_revoked" } = {},
) {
  const io = ioInstance || activeIOInstance;
  const uid = String(userId?._id || userId || "").trim();
  if (!io || !uid) {
    return 0;
  }

  const normalizedTarget = targetDeviceUid ? String(targetDeviceUid).trim() : null;
  const normalizedExclude = excludeDeviceUid ? String(excludeDeviceUid).trim() : null;
  const payload = {
    reason,
    targetDeviceUid: normalizedTarget,
    excludeDeviceUid: normalizedExclude,
    at: new Date().toISOString(),
  };

  // Emit to user room with targetDeviceUid / excludeDeviceUid filter metadata
  io.to(`user:${uid}`).emit("force_logout", payload);

  // Also explicitly disconnect matching live sockets when deviceUid is known on socket
  let disconnectedCount = 0;
  if (io.sockets?.sockets) {
    const socketIds = pruneUserSockets(io, uid);
    for (const socketId of socketIds) {
      const sock =
        typeof io.sockets.sockets.get === "function"
          ? io.sockets.sockets.get(socketId)
          : io.sockets.sockets[socketId];
      if (!sock) continue;
      const sockDeviceUid = sock.user?.deviceUid
        ? String(sock.user.deviceUid).trim()
        : null;
      if (!sockDeviceUid) continue;

      const shouldDisconnect = normalizedTarget
        ? sockDeviceUid === normalizedTarget
        : normalizedExclude
          ? sockDeviceUid !== normalizedExclude
          : true;

      if (shouldDisconnect) {
        disconnectedCount += 1;
        try {
          sock.emit("force_logout", payload);
          setTimeout(() => {
            try {
              sock.disconnect(true);
            } catch (_) {}
          }, 120);
        } catch (_) {}
      }
    }
  }

  return disconnectedCount;
}

module.exports = {
  initializeChatSocketServer,
  getUserDeliveryContext,
  getLiveSocketMetrics,
  getUserConnectedSocketsSnapshot,
  forceLogoutUserDevices,
  emitMessageToRecipients,
  emitConversationToUsers,
  emitConversationToMembers,
  leaveUserFromConversationRoom,
  _presenceGrace: {
    registerUserSocket,
    unregisterUserSocket,
    scheduleOfflineGracePublish,
    cancelPendingOfflinePublish,
    publishAggregatedPresence,
    pendingOfflineTimers,
    publishedPresenceState,
    socketPresence,
    userSockets,
  },
};
