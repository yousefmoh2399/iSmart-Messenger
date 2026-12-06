const mongoose = require("mongoose");
const { createHash, randomBytes } = require("node:crypto");
const User = require("../../models/user.model");
const ApiError = require("../../utils/api-error");
const logger = require("../../utils/logger");

const channels = {
  backup: { username: "ismart-backup-service", fullName: "ismart Backup" },
  health: { username: "ismart-system-service", fullName: "ismart System" },
};

const Settings = mongoose.model("OpsNoticeSettings", new mongoose.Schema({
  _id: { type: String, enum: Object.keys(channels) },
  recipients: [{ type: mongoose.Schema.Types.ObjectId, ref: "User" }],
}, { timestamps: true }));

const noticeSchema = new mongoose.Schema({
  _id: String,
  channel: { type: String, required: true },
  text: { type: String, required: true },
  recipients: [{ type: mongoose.Schema.Types.ObjectId, ref: "User" }],
  nextAttemptAt: Date,
  attempts: { type: Number, default: 0 },
  finishedAt: Date,
  failed: Boolean,
}, { timestamps: true });
noticeSchema.index({ finishedAt: 1 }, { expireAfterSeconds: 30 * 86400 });
noticeSchema.index({ nextAttemptAt: 1, finishedAt: 1 });
const Notice = mongoose.model("OpsChatNotice", noticeSchema);

function validateChannel(channel) {
  if (!Object.hasOwn(channels, channel)) throw new ApiError(404, "نوع التنبيه غير موجود.");
}

async function listRecipients(channel, { query = "" } = {}) {
  validateChannel(channel);
  const config = await Settings.findById(channel).lean();
  const ids = (config?.recipients || []).map(String);
  const escaped = String(query).trim().slice(0, 80).replace(/[.*+?^$\{\}()|[\]\\]/g, "\\$&");
  const filters = { isActive: true, username: { $nin: Object.values(channels).map((entry) => entry.username) } };
  const active = await User.find({
    ...filters,
    ...(escaped ? { $or: [{ username: new RegExp(escaped, "i") }, { fullName: new RegExp(escaped, "i") }] } : {}),
  }).select("username fullName").sort({ fullName: 1, username: 1 }).limit(80).lean();
  const selected = ids.length
    ? await User.find({ ...filters, _id: { $in: ids } }).select("username fullName").lean()
    : [];
  const users = new Map([...selected, ...active].map((user) => [
    String(user._id),
    { id: String(user._id), username: user.username, fullName: user.fullName },
  ]));
  return { recipients: selected.map((user) => String(user._id)), users: [...users.values()] };
}

async function setRecipients(channel, ids) {
  validateChannel(channel);
  const selected = [...new Set(ids.map(String))];
  const users = await User.find({
    _id: { $in: selected },
    isActive: true,
    username: { $nin: Object.values(channels).map((entry) => entry.username) },
  }).select("_id").lean();
  if (users.length !== selected.length) throw new ApiError(400, "اختر حسابات نشطة لاستلام التنبيهات.");
  await Settings.updateOne({ _id: channel }, { $set: { recipients: selected } }, { upsert: true });
}

async function enqueueNotice(channel, id, text) {
  validateChannel(channel);
  const config = await Settings.findById(channel).lean();
  if (!config?.recipients.length) return;
  await Notice.updateOne({ _id: id }, {
    $setOnInsert: { channel, text, recipients: config.recipients, nextAttemptAt: new Date() },
  }, { upsert: true });
}

async function getBot(channel) {
  const { username, fullName } = channels[channel];
  return User.findOneAndUpdate(
    { username, systemNotificationSource: channel },
    { $set: { fullName, isActive: false }, $setOnInsert: {
      role: "user", passwordHash: randomBytes(32).toString("hex"),
    } },
    { upsert: true, new: true },
  ).lean();
}

async function deliverNotice(io, notice) {
  const config = await Settings.findById(notice.channel).lean();
  const selected = new Set((config?.recipients || []).map(String));
  const recipients = notice.recipients.filter((recipient) => selected.has(String(recipient)));
  const users = await User.find({ _id: { $in: recipients }, isActive: true }).select("_id").lean();
  if (users.length === 0) return;
  const bot = await getBot(notice.channel);
  const actor = { id: String(bot._id), role: "admin" };
  const { createConversation, createMessage } = require("../../chat/services/chat.service");
  const { emitConversationToUsers, emitMessageToRecipients } = require("../../chat/sockets/chat.socket");
  const { sendChatPushNotifications } = require("../../services/push-notification.service");

  for (const user of users) {
    const recipient = String(user._id);
    const conversation = await createConversation(actor, { type: "direct", memberIds: [recipient] });
    const clientMessageId = createHash("sha256").update(notice._id + ":" + recipient).digest("hex");
    const result = await createMessage(actor, {
      conversationId: conversation.id, content: notice.text, clientMessageId,
    });
    if (io && !result.alreadyExists) {
      emitMessageToRecipients(io, { ...result.message, conversationType: "direct" }, [recipient]);
      await emitConversationToUsers(io, conversation.id, [recipient]);
    }
    if (!result.alreadyExists) {
      // The message is already persisted. A push failure must not cause a duplicate.
      await sendChatPushNotifications({
        recipientUserIds: [recipient],
        conversation: result.conversation,
        message: result.message,
        senderName: bot.fullName,
      }).catch((error) => logger.warn("ops.notice_push_failed", { message: error.message }));
    }
  }
}

async function deliverPendingNotices(io) {
  const now = new Date();
  const claimedUntil = new Date(now.getTime() + 5 * 60_000);
  const notice = await Notice.findOneAndUpdate(
    { finishedAt: null, nextAttemptAt: { $lte: now } },
    { $set: { nextAttemptAt: claimedUntil }, $inc: { attempts: 1 } },
    { sort: { nextAttemptAt: 1 }, new: true },
  ).lean();
  if (!notice) return;
  const claim = { _id: notice._id, nextAttemptAt: claimedUntil };
  try {
    await deliverNotice(io, notice);
    await Notice.updateOne(claim, { $set: { finishedAt: new Date() } });
  } catch (error) {
    logger.warn("ops.notice_delivery_failed", { channel: notice.channel, id: notice._id, message: error.message });
    const failed = notice.attempts >= 12;
    await Notice.updateOne(claim, { $set: failed
      ? { failed, finishedAt: new Date() }
      : { nextAttemptAt: new Date(Date.now() + 60_000) },
    });
  }
}

module.exports = { enqueueNotice, listRecipients, setRecipients, deliverPendingNotices };
