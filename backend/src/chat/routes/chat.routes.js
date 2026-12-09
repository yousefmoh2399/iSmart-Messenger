const express = require("express");
const rateLimit = require("express-rate-limit");
const { body, param, query } = require("express-validator");
const { chatUpload } = require("../utils/chat-upload");
const { chatTransferUpload } = require("../utils/chat-transfer-upload");
const { conversationAvatarUpload } = require("../utils/conversation-avatar-upload");
const {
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
  getMessageReadReceiptsHandler,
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
  votePoll,
  togglePoll,
  exportPoll,
  postChatTransfer,
  downloadChatTransfer,
  getAuditLogs,
  getSystemErrors,
} = require("../controllers/chat.controller");
const { requireAuth } = require("../../middleware/auth.middleware");
const validateRequest = require("../../middleware/validate.middleware");

const router = express.Router();

const messageLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 180,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: (req) => req.user?._id?.toString() || req.ip,
  message: {
    message: "تم تجاوز عدد الرسائل المسموح في الدقيقة. حاول مرة أخرى بعد قليل.",
  },
});

router.get(
  "/conversations/:id/avatar",
  [param("id").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  downloadConversationAvatar,
);

router.use(requireAuth);

router.get("/users", getChatDirectoryUsers);
router.get("/roles", getChatRoles);
router.get("/conversations", getConversations);
router.get("/admin/conversations", getManageableConversations);
router.post("/transfers", chatTransferUpload.single("file"), postChatTransfer);
router.get(
  "/transfers/:id/download",
  [param("id").isString().trim().isLength({ min: 8, max: 64 })],
  validateRequest,
  downloadChatTransfer,
);

router.post(
  "/conversations",
  [
    body("type")
      .isIn(["direct", "group", "department", "broadcast"])
      .withMessage("نوع المحادثة غير صالح."),
    body("name").optional().isString(),
    body("description").optional().isString(),
    body("memberIds").optional().isArray(),
    body("adminIds").optional().isArray(),
    body("departmentId").optional({ nullable: true }).isMongoId(),
  ],
  validateRequest,
  createChatConversation,
);

router.get(
  "/conversations/:id",
  [param("id").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  getConversation,
);

router.put(
  "/conversations/:id",
  [
    param("id").isMongoId().withMessage("معرّف المحادثة غير صالح."),
    body("name").optional().isString(),
    body("description").optional().isString(),
    body("memberIds").optional().isArray(),
    body("adminIds").optional().isArray(),
    body("isArchived").optional().isBoolean(),
    body("isActive").optional().isBoolean(),
  ],
  validateRequest,
  updateChatConversation,
);

router.post(
  "/conversations/:id/avatar",
  [param("id").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  conversationAvatarUpload.single("avatar"),
  uploadConversationAvatar,
);

router.delete(
  "/conversations/:id/avatar",
  [param("id").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  deleteConversationAvatar,
);

router.patch(
  "/conversations/:id/preferences",
  [
    param("id").isMongoId().withMessage("معرّف المحادثة غير صالح."),
    body("isMuted").optional().isBoolean(),
    body("mutedUntil").optional({ nullable: true }).isISO8601().toDate(),
    body("isArchived").optional().isBoolean(),
    body("isPinned").optional().isBoolean(),
    body("isFavorite").optional().isBoolean(),
  ],
  validateRequest,
  updateChatConversationPreferences,
);

router.patch(
  "/conversations/:id/pinned-message",
  [
    param("id").isMongoId().withMessage("معرّف المحادثة غير صالح."),
    body("content")
      .isString()
      .trim()
      .isLength({ min: 1, max: 2000 })
      .withMessage("محتوى الرسالة مطلوب."),
  ],
  validateRequest,
  setGroupPinnedMessage,
);

router.delete(
  "/conversations/:id/pinned-message",
  [param("id").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  clearGroupPinnedMessage,
);

router.delete(
  "/conversations/:id",
  [param("id").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  deleteChatConversation,
);

router.post(
  "/conversations/:id/join",
  [param("id").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  joinChatConversation,
);

router.post(
  "/conversations/:id/leave",
  [param("id").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  leaveChatConversation,
);

router.get(
  "/conversations/:id/members",
  [param("id").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  getConversationMembers,
);

router.post(
  "/conversations/:id/members",
  [
    param("id").isMongoId().withMessage("معرّف المحادثة غير صالح."),
    body("userIds").isArray({ min: 1 }).withMessage("قائمة الأعضاء مطلوبة."),
  ],
  validateRequest,
  addMembers,
);

router.delete(
  "/conversations/:id/members/:userId",
  [
    param("id").isMongoId().withMessage("معرّف المحادثة غير صالح."),
    param("userId").isMongoId().withMessage("معرّف المستخدم غير صالح."),
  ],
  validateRequest,
  removeMember,
);

router.post(
  "/conversations/:id/admins/:userId",
  [
    param("id").isMongoId().withMessage("معرّف المحادثة غير صالح."),
    param("userId").isMongoId().withMessage("معرّف المستخدم غير صالح."),
  ],
  validateRequest,
  promoteMemberAdmin,
);

router.delete(
  "/conversations/:id/admins/:userId",
  [
    param("id").isMongoId().withMessage("معرّف المحادثة غير صالح."),
    param("userId").isMongoId().withMessage("معرّف المستخدم غير صالح."),
  ],
  validateRequest,
  demoteMemberAdmin,
);

router.post(
  "/conversations/:id/blocked-members/:userId",
  [
    param("id").isMongoId().withMessage("معرّف المحادثة غير صالح."),
    param("userId").isMongoId().withMessage("معرّف المستخدم غير صالح."),
  ],
  validateRequest,
  blockMember,
);

router.delete(
  "/conversations/:id/blocked-members/:userId",
  [
    param("id").isMongoId().withMessage("معرّف المحادثة غير صالح."),
    param("userId").isMongoId().withMessage("معرّف المستخدم غير صالح."),
  ],
  validateRequest,
  unblockMember,
);

router.get(
  "/conversations/:id/messages",
  [
    param("id").isMongoId().withMessage("معرّف المحادثة غير صالح."),
    query("cursor").optional().isMongoId().withMessage("المؤشر غير صالح."),
    query("messageId").optional().isMongoId().withMessage("معرّف الرسالة غير صالح."),
    query("limit").optional().isInt({ min: 1, max: 100 }),
  ],
  validateRequest,
  getConversationMessages,
);

router.get(
  "/messages/:id/read-receipts",
  [param("id").isMongoId().withMessage("معرف الرسالة غير صالح.")],
  validateRequest,
  getMessageReadReceiptsHandler,
);

router.post(
  "/messages",
  messageLimiter,
  chatUpload.single("file"),
  [
    body("conversationId").isMongoId().withMessage("معرّف المحادثة مطلوب."),
    body("content").optional().isString(),
    body("clientMessageId")
      .optional()
      .isString()
      .isLength({ min: 1, max: 100 }),
    body("messageType")
      .optional()
      .isIn([
        "text",
        "file",
        "image",
        "pdf",
        "audio",
        "system",
        "poll",
        "checklist",
        "gif",
      ])
      .withMessage("نوع الرسالة غير صالح."),
    body("forwardFromMessageId").optional({ nullable: true }).isMongoId(),
    body("replyToMessageId").optional({ nullable: true }).isMongoId(),
    body("fileName").optional().isString().isLength({ min: 1, max: 255 }),
    body("isScheduled").optional().toBoolean(),
    body("scheduledFor").optional().isISO8601(),
    body("isSilent").optional().toBoolean(),
  ],
  validateRequest,
  postChatMessage,
);

router.patch(
  "/messages/:id",
  [
    param("id").isMongoId().withMessage("معرّف الرسالة غير صالح."),
    body("content").isString().withMessage("محتوى الرسالة مطلوب."),
  ],
  validateRequest,
  patchChatMessage,
);

router.patch(
  "/messages/:id/reactions",
  [
    param("id").isMongoId().withMessage("معرّف الرسالة غير صالح."),
    body("emoji").isString().notEmpty().withMessage("الإيموجي مطلوب."),
  ],
  validateRequest,
  reactToChatMessage,
);

router.post("/messages/:id/nudge", [param("id").isMongoId()], validateRequest, nudgeChatMessage);

router.patch("/messages/:id/favorite", toggleFavoriteChatMessage);

router.patch(
  "/messages/:id/seen",
  [param("id").isMongoId().withMessage("معرّف الرسالة غير صالح.")],
  validateRequest,
  markSingleMessageSeen,
);

router.patch(
  "/messages/:id/poll/toggle",
  requireAuth,
  [param("id").isMongoId().withMessage("معرّف الرسالة غير صالح.")],
  validateRequest,
  togglePoll,
);

router.post(
  "/messages/:id/poll/vote",
  [
    param("id").isMongoId().withMessage("معرّف الرسالة غير صالح."),
    body("optionIds").isArray().withMessage("يجب إرسال مصفوفة بالخيارات."),
  ],
  validateRequest,
  votePoll,
);

router.get(
  "/messages/:id/poll/export",
  [param("id").isMongoId().withMessage("معرّف الرسالة غير صالح.")],
  validateRequest,
  exportPoll,
);

router.delete(
  "/messages/:id/self",
  [param("id").isMongoId().withMessage("معرّف الرسالة غير صالح.")],
  validateRequest,
  hideMessageForMe,
);

router.delete(
  "/messages/:id",
  [param("id").isMongoId().withMessage("معرّف الرسالة غير صالح.")],
  validateRequest,
  removeMessage,
);

router.post(
  "/messages/:id/send-now",
  [param("id").isMongoId().withMessage("معرّف الرسالة غير صالح.")],
  validateRequest,
  sendScheduledMessage,
);

router.post(
  "/conversations/:id/seen",
  [param("id").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  markSeen,
);

router.get(
  "/admin/audit-logs",
  [
    query("departmentId").optional().isMongoId(),
    query("limit").optional().isInt({ min: 1, max: 200 }),
  ],
  validateRequest,
  getAuditLogs,
);

router.get(
  "/admin/system-errors",
  [
    query("statusCode").optional().isInt({ min: 400, max: 599 }),
    query("limit").optional().isInt({ min: 1, max: 200 }),
  ],
  validateRequest,
  getSystemErrors,
);

router.get(
  "/messages/favorites",
  [
    query("cursor").optional().isMongoId(),
    query("limit").optional().isInt({ min: 1, max: 100 }),
  ],
  validateRequest,
  getFavoriteChatMessages,
);

router.get(
  "/search/messages",
  [
    query("q").optional().isString(),
    query("conversationId").optional().isMongoId(),
    query("cursor").optional().isMongoId(),
    query("limit").optional().isInt({ min: 1, max: 100 }),
  ],
  validateRequest,
  searchChatMessages,
);

router.get(
  "/presence/:userId",
  [param("userId").isMongoId().withMessage("معرّف المستخدم غير صالح.")],
  validateRequest,
  getPresence,
);

router.get(
  "/messages/:conversationId/:storedName/file",
  [param("conversationId").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  getAttachmentFile,
);

router.get(
  "/messages/:conversationId/:storedName/download",
  [param("conversationId").isMongoId().withMessage("معرّف المحادثة غير صالح.")],
  validateRequest,
  downloadAttachment,
);

router.post(
  "/messages/:id/rehydrate/request",
  [param("id").isMongoId().withMessage("Invalid message id.")],
  validateRequest,
  requestAttachmentRestore,
);

router.post(
  "/messages/:id/rehydrate",
  chatUpload.single("file"),
  [param("id").isMongoId().withMessage("Invalid message id.")],
  validateRequest,
  restoreAttachment,
);

const {
  getFolders,
  postFolder,
  putFolder,
  patchFolderMembership,
  removeFolder,
  putFoldersReorder,
} = require("../controllers/chat-folder.controller");

router.get("/folders", getFolders);
router.post(
  "/folders",
  [body("name").isString().notEmpty()],
  validateRequest,
  postFolder,
);
router.put("/folders/reorder", putFoldersReorder);
router.put(
  "/folders/:folderId",
  [param("folderId").isMongoId()],
  validateRequest,
  putFolder,
);
router.patch(
  "/folders/:folderId/membership",
  [
    param("folderId").isMongoId(),
    body("conversationId").isMongoId(),
    body("action").optional().isIn(["add", "remove"]),
  ],
  validateRequest,
  patchFolderMembership,
);
router.delete(
  "/folders/:folderId",
  [param("folderId").isMongoId()],
  validateRequest,
  removeFolder,
);

const {
  getMyStickers,
  putMyStickers,
  postMySticker,
  deleteMySticker,
} = require("../controllers/user-stickers.controller");

router.get("/stickers", getMyStickers);
router.put("/stickers", putMyStickers);
router.post("/stickers", postMySticker);
router.delete("/stickers/:id", deleteMySticker);

module.exports = router;
