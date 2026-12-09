const mongoose = require("mongoose");
const ApiError = require("../../utils/api-error");
const asyncHandler = require("../../utils/async-handler");
const logger = require("../../utils/logger");
const { sendUploadFile } = require("../../utils/send-upload-file");
const Message = require("../models/message.model");
const Conversation = require("../models/conversation.model");
const User = require("../../models/user.model");
const { attachmentBaseName, attachmentContentType } = require("../services/chat-attachment.service");
const { listRoles } = require("../services/role.service");
const { getUnreadCountsForUser } = require("../services/chat-member-state.service");
const {
  getVisibleUsersForChat,
  getConversationById,
  getConversationRoom,
  listConversationsForUser,
  listManageableConversations,
  getConversationDetailsForUser,
  getConversationSnapshotForUserId,
  createConversation,
  updateConversation,
  updateConversationAvatar,
  removeConversationAvatar,
  getConversationAvatarFilePath,
  updateConversationPreferences,
  setConversationPinnedMessage,
  clearConversationPinnedMessage,
  deleteConversation,
  listMessagesForConversation,
  createMessage,
  markConversationDelivered,
  markMessageDeliveredForUsers,
  updateMessage,
  toggleMessageReaction,
  toggleMessageFavorite,
  markConversationSeen,
  markMessageSeen,
  deleteMessage,
  joinConversation,
  leaveConversation,
  listConversationMembers,
  addConversationMembers,
  removeConversationMember,
  promoteConversationAdmin,
  demoteConversationAdmin,
  blockConversationMember,
  unblockConversationMember,
  searchMessages,
  listFavoriteMessages,
  getUserPresence,
  getMessageAttachment,
  requestAttachmentRehydrate,
  restoreAttachmentFromSender,
  getMessageReadReceipts,
  votePollMessage,
  togglePollMessage,
  exportPollToExcel,
  assertConversationAccess,
} = require("../services/chat.service");
const { listAuditLogs } = require("../services/audit.service");
const { listSystemErrors } = require("../services/system-error.service");
const { sendScheduledNow } = require("../../services/scheduler.service");
const {
  createChatTransfer,
  getChatTransferForUser,
} = require("../services/chat-transfer.service");
const { sendChatResponse } = require("../utils/chat-response");
const {
  getUserDeliveryContext,
  leaveUserFromConversationRoom,
} = require("../sockets/chat.socket");
const {
  sendChatPushNotifications,
  sendChatReactionPushNotifications,
  sendDismissPushNotification,
} = require("../../services/push-notification.service");

const ADMIN_CHAT_ATTACHMENT_MAX_BYTES = 200 * 1024 * 1024;
const USER_CHAT_ATTACHMENT_MAX_BYTES = 20 * 1024 * 1024;
const USER_DIRECT_TRANSFER_MAX_BYTES = 30 * 1024 * 1024;

async function resolveConversationAudienceUserIds(conversationId) {
  const conversation = await Conversation.findOne({
    _id: conversationId,
    deletedAt: null,
  })
    .select("type members departmentId")
    .lean();

  if (!conversation) {
    return [];
  }

  const userIds = new Set(
    (conversation.members || [])
      .map((entry) => entry?.toString?.() || entry)
      .filter(Boolean)
      .map(String),
  );

  if (conversation.type === "department" && conversation.departmentId) {
    const rawDeptId = conversation.departmentId.toString();
    const deptMatchValues = [
      rawDeptId,
      ...(mongoose.Types.ObjectId.isValid(rawDeptId)
        ? [new mongoose.Types.ObjectId(rawDeptId)]
        : []),
    ];
    const departmentUsers = await User.find(
      {
        $or: [
          { departmentId: { $in: deptMatchValues } },
          { departmentIds: { $in: deptMatchValues } },
        ],
        isActive: true,
      },
      "_id",
    ).lean();
    for (const user of departmentUsers) {
      userIds.add(user._id.toString());
    }
  }

  if (conversation.type === "broadcast") {
    for (const p of conversation.broadcastPublisherIds || []) {
      const pId = p?._id ? p._id.toString() : p?.toString?.() || String(p);
      if (pId) userIds.add(pId);
    }
  }

  return [...userIds];
}

async function emitUnreadCount(io, userId, conversationId) {
  try {
    const unreadMap = await getUnreadCountsForUser(userId);
    io.to(`user:${userId}`).emit("unread_count_updated", {
      conversationId,
      unreadCount: unreadMap[conversationId] || 0,
      unreadMap,
    });
  } catch (_) {}
}

function emitMessageToRecipients(io, message, recipientUserIds = []) {
  const deliveredUsers = new Set(
    (message.deliveredTo || [])
      .map((entry) => entry.userId?.toString?.() || entry.userId)
      .filter(Boolean),
  );
  for (const userId of recipientUserIds) {
    deliveredUsers.add(String(userId));
  }

  // Deduplicate across rooms using chained .to() so each socket receives receive_message exactly ONCE
  let messageTarget = io.to(getConversationRoom(message.conversationId));
  if (message.senderId) {
    messageTarget = messageTarget.to(`user:${message.senderId}`);
  }
  for (const userId of deliveredUsers) {
    messageTarget = messageTarget.to(`user:${userId}`);
  }
  messageTarget.emit("receive_message", message);

  // Delivery receipts: sender needs to know when delivered!
  for (const userId of deliveredUsers) {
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


async function emitMessageUpdated(io, message) {
  if (!io || !message?.conversationId) return;
  const [audienceUserIds, storedMessage] = await Promise.all([
    resolveConversationAudienceUserIds(message.conversationId),
    Message.findById(message.id).select("hiddenFor").lean(),
  ]);
  let target = io.to(getConversationRoom(message.conversationId));
  if (message.senderId) {
    target = target.to(`user:${message.senderId}`);
  }
  for (const userId of audienceUserIds) {
    target = target.to(`user:${userId}`);
  }
  for (const userId of storedMessage?.hiddenFor || []) {
    target = target.except(`user:${userId}`);
  }
  target.emit("message_updated", message);
}

async function emitMessageDeleted(io, conversationId, messageId) {
  if (!io || !conversationId) return;
  const audienceUserIds = await resolveConversationAudienceUserIds(
    conversationId,
  );
  let target = io.to(getConversationRoom(conversationId));
  for (const userId of audienceUserIds) {
    target = target.to(`user:${userId}`);
  }
  target.emit("message_deleted", {
    messageId,
    conversationId,
  });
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

async function emitConversationToMembers(
  io,
  conversationId,
  extraUserIds = [],
) {
  const audienceUserIds =
    await resolveConversationAudienceUserIds(conversationId);
  emitConversationToUsers(io, conversationId, [
    ...audienceUserIds,
    ...(extraUserIds || []),
  ]);
}

const getChatDirectoryUsers = asyncHandler(async (req, res) => {
  const { users, pagination } = await getVisibleUsersForChat(
    req.user,
    req.query,
  );
  sendChatResponse(res, {
    data: { users, pagination },
    legacy: { users, pagination },
  });
});

const postChatTransfer = asyncHandler(async (req, res) => {
  if (!req.file) {
    throw new ApiError(400, "Transfer file is required.");
  }

  let allowedBytes = req.user.role === "admin"
    ? ADMIN_CHAT_ATTACHMENT_MAX_BYTES
    : USER_DIRECT_TRANSFER_MAX_BYTES;
    
  if (req.user?.maxAttachmentSizeMB) {
    allowedBytes = Math.max(allowedBytes, req.user.maxAttachmentSizeMB * 1024 * 1024);
  }

  if (Number(req.file.size || 0) > allowedBytes) {
    try {
      fs.unlinkSync(req.file.path);
    } catch (_) {}
    throw new ApiError(
      400,
      `حجم الملف يتجاوز الحد المسموح به (${Math.round(allowedBytes / (1024 * 1024))} ميجا) لحسابك.`,
    );
  }

  const transfer = createChatTransfer(req.user, req.file, req.body || {});
  sendChatResponse(res, {
    status: 201,
    data: { transfer },
    legacy: { transfer },
  });
});

const downloadChatTransfer = asyncHandler(async (req, res) => {
  const transfer = await getChatTransferForUser(req.user, req.params.id);
  if (transfer.fileSize > 0) {
    res.setHeader("Content-Length", String(transfer.fileSize));
  }
  await sendUploadFile(res, transfer.storedFilePath, {
    contentType: transfer.mimeType || "application/octet-stream",
    disposition: "attachment",
    fileName: transfer.fileName || "file",
    notFoundMessage: "Transfer file is no longer available.",
    logLabel: "chat-transfer-download",
  });
});

const getChatRoles = asyncHandler(async (req, res) => {
  const roles = await listRoles();
  sendChatResponse(res, {
    data: { roles },
    legacy: { roles },
  });
});

const getConversations = asyncHandler(async (req, res) => {
  const conversations = await listConversationsForUser(req.user);
  sendChatResponse(res, {
    data: { conversations },
    legacy: { conversations },
  });
});

const getManageableConversations = asyncHandler(async (req, res) => {
  const conversations = await listManageableConversations(req.user);
  sendChatResponse(res, {
    data: { conversations },
    legacy: { conversations },
  });
});

const createChatConversation = asyncHandler(async (req, res) => {
  const conversation = await createConversation(req.user, req.body);
  const io = req.app.get("io");
  const hasMessages = Boolean(
    conversation.lastMessage &&
    (conversation.lastMessage.id || conversation.lastMessage.createdAt)
  );
  if (io && (conversation.type !== "direct" || hasMessages)) {
    emitConversationToMembers(io, conversation.id);
  }
  sendChatResponse(res, {
    status: 201,
    data: { conversation },
    legacy: { conversation },
  });
});

const updateChatConversation = asyncHandler(async (req, res) => {
  const conversation = await updateConversation(
    req.user,
    req.params.id,
    req.body,
  );
  const io = req.app.get("io");
  if (io) {
    const payload = {
      conversationId: conversation.id,
      isActive: conversation.isActive,
    };
    io.to(`conversation:${conversation.id}`).emit(
      "conversation_state_changed",
      payload,
    );

    const audienceUserIds = await resolveConversationAudienceUserIds(
      conversation.id,
    );
    for (const userId of audienceUserIds) {
      io.to(`user:${userId}`).emit("conversation_state_changed", payload);
    }
    emitConversationToMembers(io, conversation.id);
  }
  sendChatResponse(res, {
    data: { conversation },
    legacy: { conversation },
  });
});


const uploadConversationAvatar = asyncHandler(async (req, res) => {
  const conversation = await updateConversationAvatar(
    req.user,
    req.params.id,
    req.file,
  );
  const io = req.app.get("io");
  if (io) {
    emitConversationToMembers(io, conversation.id);
  }
  sendChatResponse(res, {
    data: { conversation },
    legacy: { conversation },
  });
});

const deleteConversationAvatar = asyncHandler(async (req, res) => {
  const conversation = await removeConversationAvatar(
    req.user,
    req.params.id,
  );
  const io = req.app.get("io");
  if (io) {
    emitConversationToMembers(io, conversation.id);
  }
  sendChatResponse(res, {
    data: { conversation },
    legacy: { conversation },
  });
});

const downloadConversationAvatar = asyncHandler(async (req, res) => {
  const { id } = req.params;
  const filePath = await getConversationAvatarFilePath(id);
  await sendUploadFile(res, filePath, {
    cacheControl: String(req.query?.v || "").trim() ? "private, max-age=604800, immutable" : "private, max-age=1800",
    disposition: "inline",
    notFoundMessage: "Avatar not found.",
    logLabel: "conversation-avatar-download",
  });
});

const updateChatConversationPreferences = asyncHandler(async (req, res) => {
  const conversation = await updateConversationPreferences(
    req.user,
    req.params.id,
    req.body,
  );
  const io = req.app.get("io");
  if (io) {
    io.to(`user:${req.user.id}`).emit("conversation_updated", conversation);
  }
  sendChatResponse(res, {
    data: { conversation },
    legacy: { conversation },
  });
});

const setGroupPinnedMessage = asyncHandler(async (req, res) => {
  const result = await setConversationPinnedMessage(
    req.user,
    req.params.id,
    req.body,
  );
  const io = req.app.get("io");
  if (io) {
    emitConversationToMembers(io, result.conversation.id);
    if (result.systemMessage) {
      emitMessageToRecipients(io, result.systemMessage);
    }
  }
  sendChatResponse(res, {
    data: { conversation: result.conversation },
    legacy: { conversation: result.conversation },
  });
});

const clearGroupPinnedMessage = asyncHandler(async (req, res) => {
  const result = await clearConversationPinnedMessage(req.user, req.params.id);
  const io = req.app.get("io");
  if (io) {
    emitConversationToMembers(io, result.conversation.id);
    if (result.systemMessage) {
      emitMessageToRecipients(io, result.systemMessage);
    }
  }
  sendChatResponse(res, {
    data: { conversation: result.conversation },
    legacy: { conversation: result.conversation },
  });
});

const deleteChatConversation = asyncHandler(async (req, res) => {
  const scope = String(req.query.scope || "self").toLowerCase();
  const deleted = await deleteConversation(req.user, req.params.id, { scope });
  const io = req.app.get("io");
  if (io && deleted) {
    if (deleted.mode === "global_deleted") {
      const payload = { conversationId: deleted.conversationId };
      io.to(`conversation:${deleted.conversationId}`).emit(
        "conversation_deleted",
        payload,
      );
      for (const userId of deleted.memberIds || []) {
        io.to(`user:${userId}`).emit("conversation_deleted", payload);
      }
    } else if (deleted.mode === "self_deleted") {
      const payload = { conversationId: deleted.conversationId };
      io.to(`user:${req.user.id}`).emit("conversation_deleted", payload);
    } else if (deleted.mode === "self_cleared" && deleted.conversation) {
      io.to(`user:${req.user.id}`).emit(
        "conversation_updated",
        deleted.conversation,
      );
    }
  }
  sendChatResponse(res, {
    data: {
      deleted: deleted.mode === "global_deleted" || deleted.mode === "self_deleted",
      cleared: deleted.mode === "self_cleared",
      conversation: deleted.conversation || null,
    },
    legacy: {
      deleted: deleted.mode === "global_deleted" || deleted.mode === "self_deleted",
      cleared: deleted.mode === "self_cleared",
      conversation: deleted.conversation || null,
    },
  });
});

const getConversation = asyncHandler(async (req, res) => {
  const conversation = await getConversationDetailsForUser(
    req.user,
    req.params.id,
  );
  sendChatResponse(res, {
    data: { conversation },
    legacy: { conversation },
  });
});

const joinChatConversation = asyncHandler(async (req, res) => {
  const conversation = await joinConversation(req.user, req.params.id);
  sendChatResponse(res, {
    data: { conversation },
    legacy: { conversation },
  });
});

const leaveChatConversation = asyncHandler(async (req, res) => {
  const result = await leaveConversation(req.user, req.params.id);
  const io = req.app.get("io");
  if (io) {
    leaveUserFromConversationRoom(io, req.user.id, req.params.id);
    emitConversationToMembers(io, req.params.id, [req.user.id]);
    if (result?.systemMessage) {
      emitMessageToRecipients(io, result.systemMessage);
    }
  }
  sendChatResponse(res, {
    data: { left: true, conversation: result.conversation },
    legacy: { left: true, conversation: result.conversation },
  });
});

const getConversationMembers = asyncHandler(async (req, res) => {
  const members = await listConversationMembers(req.user, req.params.id);
  sendChatResponse(res, {
    data: { members },
    legacy: { members },
  });
});

const addMembers = asyncHandler(async (req, res) => {
  const result = await addConversationMembers(
    req.user,
    req.params.id,
    req.body.userIds || [],
  );
  const io = req.app.get("io");
  if (io) {
    emitConversationToMembers(io, result.conversation.id, result.addedUserIds);
    if (result.systemMessage) {
      emitMessageToRecipients(io, result.systemMessage);
    }
  }
  sendChatResponse(res, {
    data: { conversation: result.conversation },
    legacy: { conversation: result.conversation },
  });
});

const removeMember = asyncHandler(async (req, res) => {
  const result = await removeConversationMember(
    req.user,
    req.params.id,
    req.params.userId,
  );
  const io = req.app.get("io");
  if (io) {
    leaveUserFromConversationRoom(
      io,
      req.params.userId,
      result.conversation.id,
    );
    emitConversationToMembers(
      io,
      result.conversation.id,
      result.affectedUserIds,
    );
    if (result.systemMessage) {
      emitMessageToRecipients(io, result.systemMessage);
    }
  }
  sendChatResponse(res, {
    data: { conversation: result.conversation },
    legacy: { conversation: result.conversation },
  });
});

const promoteMemberAdmin = asyncHandler(async (req, res) => {
  const result = await promoteConversationAdmin(
    req.user,
    req.params.id,
    req.params.userId,
  );
  const io = req.app.get("io");
  if (io) {
    emitConversationToMembers(
      io,
      result.conversation.id,
      result.affectedUserIds,
    );
    if (result.systemMessage) {
      emitMessageToRecipients(io, result.systemMessage);
    }
  }
  sendChatResponse(res, {
    data: { conversation: result.conversation },
    legacy: { conversation: result.conversation },
  });
});

const demoteMemberAdmin = asyncHandler(async (req, res) => {
  const result = await demoteConversationAdmin(
    req.user,
    req.params.id,
    req.params.userId,
  );
  const io = req.app.get("io");
  if (io) {
    emitConversationToMembers(
      io,
      result.conversation.id,
      result.affectedUserIds,
    );
    if (result.systemMessage) {
      emitMessageToRecipients(io, result.systemMessage);
    }
  }
  sendChatResponse(res, {
    data: { conversation: result.conversation },
    legacy: { conversation: result.conversation },
  });
});

const blockMember = asyncHandler(async (req, res) => {
  const result = await blockConversationMember(
    req.user,
    req.params.id,
    req.params.userId,
  );
  const io = req.app.get("io");
  if (io) {
    leaveUserFromConversationRoom(io, req.params.userId, result.conversation.id);
    emitConversationToMembers(io, result.conversation.id, result.affectedUserIds);
    if (result.systemMessage) {
      emitMessageToRecipients(io, result.systemMessage);
    }
  }
  sendChatResponse(res, {
    data: { conversation: result.conversation },
    legacy: { conversation: result.conversation },
  });
});

const unblockMember = asyncHandler(async (req, res) => {
  const result = await unblockConversationMember(
    req.user,
    req.params.id,
    req.params.userId,
  );
  const io = req.app.get("io");
  if (io) {
    emitConversationToMembers(io, result.conversation.id, result.affectedUserIds);
  }
  sendChatResponse(res, {
    data: { conversation: result.conversation },
    legacy: { conversation: result.conversation },
  });
});

const getConversationMessages = asyncHandler(async (req, res) => {
  const isScheduledFlag = 
    req.query.isScheduled === "true" || 
    req.query.isScheduled === true || 
    req.query.isScheduled === "1" || 
    req.query.isScheduled === 1;

  const result = await listMessagesForConversation(req.user, req.params.id, {
    cursor: req.query.cursor || null,
    messageId: req.query.messageId || null,
    limit: req.query.limit || 50,
    isScheduled: isScheduledFlag,
  });
  sendChatResponse(res, {
    data: { messages: result.messages },
    meta: result.meta,
    legacy: { messages: result.messages, meta: result.meta },
  });
});

const postChatMessage = asyncHandler(async (req, res) => {
  if (req.file) {
    let maxBytes = req.user?.role === "admin"
      ? ADMIN_CHAT_ATTACHMENT_MAX_BYTES
      : USER_CHAT_ATTACHMENT_MAX_BYTES;

    if (req.user?.maxAttachmentSizeMB) {
      maxBytes = Math.max(maxBytes, req.user.maxAttachmentSizeMB * 1024 * 1024);
    }

    if (Number(req.file.size || 0) > maxBytes) {
      try {
        fs.unlinkSync(req.file.path);
      } catch (_) {}
      throw new ApiError(
        400,
        `حجم الملف يتجاوز الحد المسموح به (${Math.round(maxBytes / (1024 * 1024))} ميجا) لحسابك.`,
      );
    }
  }
  if (typeof req.body.metadata === "string") {
    try {
      req.body.metadata = JSON.parse(req.body.metadata);
    } catch (_) {
      req.body.metadata = null;
    }
  }
  const result = await createMessage(req.user, req.body, req.file);
  const io = req.app.get("io");

  const isScheduledFuture =
    result.message.isScheduled &&
    new Date(result.message.scheduledFor) > new Date();

  if (io && !isScheduledFuture && !result.alreadyExists) {
    const liveRecipientIds = (result.recipientUserIds || []).filter(
      (userId) => {
        const delivery = getUserDeliveryContext(io, userId);
        return delivery.hasMobile || delivery.hasDesktop || delivery.hasWeb;
      },
    );
    await markMessageDeliveredForUsers(result.message.id, liveRecipientIds);
    if (liveRecipientIds.length > 0) {
      const deliveredIds = new Set(
        (result.message.deliveredTo || []).map((entry) => String(entry.userId)),
      );
      result.message.deliveredTo = [
        ...(result.message.deliveredTo || []),
        ...liveRecipientIds
          .filter((userId) => !deliveredIds.has(String(userId)))
          .map((userId) => ({ userId, at: new Date().toISOString() })),
      ];
    }
    emitMessageToRecipients(io, {
      ...result.message,
      conversationType: result.conversation?.type,
    }, liveRecipientIds);
    const audienceIds = [
      ...new Set((result.audienceUserIds || []).map((entry) => String(entry))),
    ];
    if (audienceIds.length > 0) {
      emitConversationToUsers(io, result.message.conversationId, audienceIds);
    } else {
      emitConversationToMembers(io, result.message.conversationId);
    }

    sendChatPushNotifications({
      recipientUserIds: result.recipientUserIds || [],
      conversation: result.conversation,
      message: result.message,
      senderName: req.user.fullName || req.user.username || "New message",
    }).catch((error) => {
      logger.error("chat.push.send_failed", {
        conversationId: String(result.message.conversationId),
        messageId: String(result.message.id),
        errorName: error?.name,
        errorMessage: error?.message,
      });
    });
    sendDismissPushNotification({
      userId: req.user.id,
      conversationId: result.message.conversationId,
      throttle: true,
    }).catch(() => {});
  }
  sendChatResponse(res, {
    status: 201,
    data: result,
    legacy: result,
  });
});

const patchChatMessage = asyncHandler(async (req, res) => {
  const message = await updateMessage(req.user, req.params.id, req.body);
  const io = req.app.get("io");
  if (io) {
    await emitMessageUpdated(io, message);
    emitConversationToMembers(io, message.conversationId);
  }
  sendChatResponse(res, {
    data: { message },
    legacy: { message },
  });
});

const nudgeChatMessage = asyncHandler(async (req, res) => {
  const senderId = String(req.user.id);
  const message = await Message.findOne({
    _id: req.params.id, senderId, isDeleted: false, isScheduled: { $ne: true },
  }).select("conversationId").lean();
  if (!message) throw new ApiError(404, "الرسالة غير متاحة.");
  const conversation = await getConversationById(message.conversationId);
  await assertConversationAccess(req.user, conversation);
  const recipient = conversation.members.find((user) => user && String(user._id) !== senderId);
  if (conversation.type !== "direct" || !conversation.members.some((u) => String(u?._id) === senderId) || !recipient) {
    throw new ApiError(400, "التنبيه متاح في المحادثات الفردية فقط.");
  }
  const recipientId = String(recipient._id);
  const now = new Date();
  const claim = await Message.updateOne({
    _id: message._id, senderId, isDeleted: false, "seenBy.userId": { $ne: recipient._id },
    $or: [{ lastNudgedAt: null }, { lastNudgedAt: { $lte: new Date(now.getTime() - 300000) } }],
  }, { $set: { lastNudgedAt: now } });
  if (!claim.modifiedCount) throw new ApiError(409, "تمت قراءة الرسالة أو سبق التنبيه بها خلال آخر خمس دقائق.");
  const title = req.user.fullName || req.user.username;
  const body = "يذكّرك برسالة لم تقرأها بعد";
  const conversationId = String(message.conversationId);
  const messageId = String(message._id);
  const io = req.app.get("io");
  if (io) io.to("user:" + recipientId).emit("message_nudge", { title, conversationId, messageId });
  await sendChatPushNotifications({
    recipientUserIds: [recipientId], conversation, senderName: title,
    message: { id: messageId, senderId, conversationId, content: body },
    shouldNotifyUser: () => !io || !getUserDeliveryContext(io, recipientId).hasMobile,
  });
  res.sendStatus(204);
});

const reactToChatMessage = asyncHandler(async (req, res) => {
  const toggleResult = await toggleMessageReaction(
    req.user,
    req.params.id,
    req.body.emoji,
  );
  const message = toggleResult.message;
  const io = req.app.get("io");
  if (io) {
    await emitMessageUpdated(io, message);
    if (toggleResult.reactionAdded) {
      const senderId = String(message.senderId || "").trim();
      const reactorId = String(req.user.id);
      if (senderId && senderId !== reactorId) {
        const reactorName = req.user.fullName || req.user.username || "مستخدم";
        io.to(`user:${senderId}`).emit("message_reaction_added", {
          conversationId: message.conversationId,
          messageId: message.id,
          emoji: toggleResult.emoji,
          conversationType: toggleResult.conversationType,
          reactorName,
        });
        sendChatReactionPushNotifications({
          recipientUserIds: [senderId],
          conversationId: message.conversationId,
          messageId: message.id,
          emoji: toggleResult.emoji,
          conversationType: toggleResult.conversationType,
          reactorName,
          shouldNotifyUser: (userId) =>
            !getUserDeliveryContext(io, userId).hasMobile,
        }).catch((error) => {
          console.error(
            "Failed to send chat reaction push notification:",
            error,
          );
        });
      }
    }
  }
  sendChatResponse(res, {
    data: { message },
    legacy: { message },
  });
});

const toggleFavoriteChatMessage = asyncHandler(async (req, res) => {
  const message = await toggleMessageFavorite(req.user, req.params.id);
  const io = req.app.get("io");
  if (io) {
    io.to(`user:${req.user.id}`).emit("message_updated", message);
  }
  sendChatResponse(res, {
    data: { message },
    legacy: { message },
  });
});

const markSeen = asyncHandler(async (req, res) => {
  const messageIds = await markConversationSeen(req.user, req.params.id);
  const io = req.app.get("io");
  if (io && messageIds.length > 0) {
    const conversation = await getConversationById(req.params.id);
    const memberIds = (conversation?.members || []).map((m) =>
      m._id ? m._id.toString() : m.toString(),
    );

    let seenTarget = io.to(getConversationRoom(req.params.id));
    for (const mId of memberIds) {
      seenTarget = seenTarget.to(`user:${mId}`);
    }
    seenTarget.emit("message_seen", {
      conversationId: req.params.id,
      userId: req.user.id,
      messageIds,
    });
  }
  if (io) {
    io.to(`user:${req.user.id}`).emit("unread_count_updated", {
      conversationId: req.params.id,
      unreadCount: 0,
    });
  }
  if (messageIds.length > 0) {
    sendDismissPushNotification({
      userId: req.user.id,
      conversationId: req.params.id,
    }).catch(() => {});
  }
  sendChatResponse(res, {
    data: { messageIds },
    legacy: { messageIds },
  });
});

const markSingleMessageSeen = asyncHandler(async (req, res) => {
  const message = await markMessageSeen(req.user, req.params.id);
  sendChatResponse(res, {
    data: { message },
    legacy: { message },
  });
});

async function respondToMessageDeletion(req, res, scope) {
  const { message, mode } = await deleteMessage(req.user, req.params.id, {
    scope,
  });
  const io = req.app.get("io");
  if (io) {
    if (mode === "self") {
      io.to(`user:${req.user.id}`).emit("message_deleted", {
        messageId: message.id,
        conversationId: message.conversationId,
        scope: "self",
      });
      await emitConversationToUsers(io, message.conversationId, [req.user.id]);
    } else {
      await emitMessageDeleted(io, message.conversationId, message.id);
      emitConversationToMembers(io, message.conversationId);
    }
  }
  sendChatResponse(res, {
    data: { message },
    legacy: { message },
  });
}

const removeMessage = asyncHandler((req, res) =>
  respondToMessageDeletion(req, res, req.query.scope),
);
const hideMessageForMe = asyncHandler((req, res) =>
  respondToMessageDeletion(req, res, "self"),
);

const sendScheduledMessage = asyncHandler(async (req, res) => {
  const io = req.app.get("io");
  const message = await sendScheduledNow(req.user, req.params.id, io);
  sendChatResponse(res, {
    data: { message },
    legacy: { message },
  });
});

const searchChatMessages = asyncHandler(async (req, res) => {
  const result = await searchMessages(req.user, {
    q: req.query.q,
    conversationId: req.query.conversationId || null,
    cursor: req.query.cursor || null,
    limit: req.query.limit || 30,
  });
  sendChatResponse(res, {
    data: { messages: result.messages },
    meta: result.meta,
    legacy: { messages: result.messages, meta: result.meta },
  });
});

const getFavoriteChatMessages = asyncHandler(async (req, res) => {
  const result = await listFavoriteMessages(req.user, {
    cursor: req.query.cursor || null,
    limit: req.query.limit || 30,
  });
  sendChatResponse(res, {
    data: { items: result.items },
    meta: result.meta,
    legacy: { items: result.items, meta: result.meta },
  });
});

const getPresence = asyncHandler(async (req, res) => {
  const presence = await getUserPresence(req.user, req.params.userId);
  sendChatResponse(res, {
    data: { presence },
    legacy: { presence },
  });
});

const getAttachmentFile = asyncHandler(async (req, res) => {
  const message = await getMessageAttachment(
    req.user,
    req.params.conversationId,
    req.params.storedName,
    { requireDownload: false },
  );
  await sendUploadFile(res, message.storedFilePath, {
    contentType: attachmentContentType(message),
    disposition: "inline",
    fileName: attachmentBaseName(message.fileName) || "attachment",
    notFoundMessage: "Attachment not found.",
    logLabel: "chat-attachment-inline",
  });
});

const downloadAttachment = asyncHandler(async (req, res) => {
  const message = await getMessageAttachment(
    req.user,
    req.params.conversationId,
    req.params.storedName,
    { requireDownload: true },
  );
  await sendUploadFile(res, message.storedFilePath, {
    contentType: attachmentContentType(message),
    disposition: "attachment",
    fileName: attachmentBaseName(message.fileName) || "attachment",
    notFoundMessage: "Attachment not found.",
    logLabel: "chat-attachment-download",
  });
});

const requestAttachmentRestore = asyncHandler(async (req, res) => {
  const result = await requestAttachmentRehydrate(req.user, req.params.id);
  const io = req.app.get("io");
  if (io && result.requested && result.targetUserId) {
    io.to(`user:${result.targetUserId}`).emit(
      "attachment_rehydrate_requested",
      result.payload,
    );
  }
  sendChatResponse(res, {
    status: result.alreadyAvailable ? 200 : 202,
    data: {
      requested: result.requested,
      alreadyAvailable: result.alreadyAvailable,
    },
    legacy: {
      requested: result.requested,
      alreadyAvailable: result.alreadyAvailable,
    },
  });
});

const restoreAttachment = asyncHandler(async (req, res) => {
  const message = await restoreAttachmentFromSender(
    req.user,
    req.params.id,
    req.file,
  );
  const io = req.app.get("io");
  if (io) {
    await emitMessageUpdated(io, message);
  }
  sendChatResponse(res, {
    data: { message },
    legacy: { message },
  });
});

const getAuditLogs = asyncHandler(async (req, res) => {
  const logs = await listAuditLogs({
    actor: req.user,
    departmentId: req.query.departmentId || req.user.departmentId || null,
    limit: req.query.limit || 100,
  });
  sendChatResponse(res, {
    data: { logs },
    legacy: { logs },
  });
});

const getSystemErrors = asyncHandler(async (req, res) => {
  const logs = await listSystemErrors({
    actor: req.user,
    limit: req.query.limit || 100,
    statusCode: req.query.statusCode || null,
  });
  sendChatResponse(res, {
    data: { logs },
    legacy: { logs },
  });
});

const togglePoll = asyncHandler(async (req, res) => {
  const result = await togglePollMessage(req.user, req.params.id);

  const io = req.app.get("io");
  if (io) {
    await emitMessageUpdated(io, result.message);
  }

  sendChatResponse(res, {
    message: result.isClosed ? "تم إغلاق التصويت." : "تمت إعادة فتح التصويت.",
    data: { message: result.message, isClosed: result.isClosed },
    legacy: { message: result.message, isClosed: result.isClosed },
  });
});

const votePoll = asyncHandler(async (req, res) => {
  const result = await votePollMessage(
    req.user,
    req.params.id,
    req.body.optionIds,
  );

  const io = req.app.get("io");
  if (io) {
    await emitMessageUpdated(io, result.message);
  }

  sendChatResponse(res, {
    message: "ØªÙ… ØªØ³Ø¬ÙŠÙ„ Ø§Ù„ØªØµÙˆÙŠØª.",
    data: { message: result.message },
    legacy: { message: result.message },
  });
});

const exportPoll = asyncHandler(async (req, res) => {
  const { buffer, filename } = await exportPollToExcel(req.user, req.params.id);

  res.setHeader(
    "Content-Type",
    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  );
  res.setHeader(
    "Content-Disposition",
    `attachment; filename="${encodeURIComponent(filename)}"`,
  );

  res.send(buffer);
});

const getMessageReadReceiptsHandler = asyncHandler(async (req, res) => {
  const result = await getMessageReadReceipts(req.user, req.params.id);
  sendChatResponse(res, { data: result });
});

module.exports = {
  emitMessageUpdated,
  votePoll,
  togglePoll,
  exportPoll,
  getChatDirectoryUsers,
  getChatRoles,
  getConversations,
  getManageableConversations,
  createChatConversation,
  updateChatConversation,
  uploadConversationAvatar,
  deleteConversationAvatar,
  downloadConversationAvatar,
  updateChatConversationPreferences,
  setGroupPinnedMessage,
  clearGroupPinnedMessage,
  deleteChatConversation,
  getConversation,
  joinChatConversation,
  leaveChatConversation,
  getConversationMembers,
  addMembers,
  removeMember,
  promoteMemberAdmin,
  demoteMemberAdmin,
  blockMember,
  unblockMember,
  getConversationMessages,
  postChatMessage,
  patchChatMessage,
  nudgeChatMessage,
  reactToChatMessage,
  toggleFavoriteChatMessage,
  markSeen,
  markSingleMessageSeen,
  removeMessage,
  hideMessageForMe,
  sendScheduledMessage,
  searchChatMessages,
  getFavoriteChatMessages,
  getPresence,
  getAttachmentFile,
  downloadAttachment,
  requestAttachmentRestore,
  restoreAttachment,
  postChatTransfer,
  downloadChatTransfer,
  getAuditLogs,
  getSystemErrors,
  getMessageReadReceiptsHandler,
};
