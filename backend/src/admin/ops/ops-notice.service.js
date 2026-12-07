const mongoose = require("mongoose");
const { createHash, randomBytes } = require("node:crypto");
const User = require("../../models/user.model");
const ApiError = require("../../utils/api-error");
const logger = require("../../utils/logger");

const channels = {
  backup: { username: "ismart-backup-service", fullName: "ismart Backup" },
  health: { username: "ismart-system-service", fullName: "ismart System" },
  morning: { username: "ismart-greetings-service", fullName: "iSmart Greetings" },
};
const employeeFilter = {
  isActive: true,
  systemNotificationSource: null,
  username: { $nin: Object.values(channels).map((entry) => entry.username) },
};
const cairoDate = new Intl.DateTimeFormat("en-CA", {
  timeZone: "Africa/Cairo", year: "numeric", month: "2-digit", day: "2-digit",
});

function isGreetingDate(now, expected) {
  const date = Object.fromEntries(cairoDate.formatToParts(now).map(({ type, value }) => [type, value]));
  return expected === [date.year, date.month, date.day].join("-");
}

const Settings = mongoose.model("OpsNoticeSettings", new mongoose.Schema({
  _id: { type: String, enum: Object.keys(channels) },
  recipients: [{ type: mongoose.Schema.Types.ObjectId, ref: "User" }],
}, { timestamps: true }));

const noticeSchema = new mongoose.Schema({
  _id: String,
  channel: { type: String, required: true },
  text: String,
  recipients: [{ type: mongoose.Schema.Types.ObjectId, ref: "User" }],
  audienceCount: Number,
  broadcast: Boolean,
  variants: [String],
  validOn: String,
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
  const filters = employeeFilter;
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
    ...employeeFilter,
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

async function enqueueGreeting(id, { text, variants, broadcast = false, eligibleConfig, validOn }) {
  if (await Notice.exists({ _id: id })) return;
  const config = broadcast ? null : await Settings.findById("morning").lean();
  if (!broadcast && (!config?.recipients.length || !eligibleConfig(config))) return;
  const users = await User.find({
    ...employeeFilter,
    ...(broadcast ? {} : { _id: { $in: config?.recipients || [] } }),
  }).select("_id").lean();
  if (!users.length && !broadcast) return;
  const recipients = users.map((user) => user._id);
  await Notice.updateOne({ _id: id }, {
    $setOnInsert: {
      channel: "morning", text, variants, broadcast, recipients, validOn,
      audienceCount: recipients.length, nextAttemptAt: new Date(),
    },
  }, { upsert: true });
}

async function greetingResults(ids) {
  const rows = await Notice.find({ _id: { $in: ids } })
    .select("audienceCount recipients finishedAt failed").lean();
  return new Map(rows.map((row) => [row._id, {
    audience: row.audienceCount,
    pending: row.recipients.length,
    status: row.failed ? "failed" : row.finishedAt ? "completed" : "queued",
  }]));
}

function greetingText(notice, user) {
  const variants = notice.variants;
  if (!variants?.length) return notice.text;
  const seed = createHash("sha256").update(notice._id + ":" + user._id).digest().readUInt32BE(0);
  return variants[seed % variants.length].replaceAll("{name}", () => user.fullName?.trim() || user.username);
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

async function deliverNotice(io, notice, batch, markProcessed) {
  const config = notice.broadcast ? null : await Settings.findById(notice.channel).lean();
  const selected = new Set((config?.recipients || []).map(String));
  const recipients = notice.broadcast ? batch : batch.filter((recipient) => selected.has(String(recipient)));
  const users = await User.find({ _id: { $in: recipients }, ...employeeFilter })
    .select("_id fullName username").lean();
  if (users.length === 0) return;
  const bot = await getBot(notice.channel);
  const actor = { id: String(bot._id), role: "admin" };
  const { createConversation, createMessage } = require("../../chat/services/chat.service");
  const { emitConversationToUsers, emitMessageToRecipients } = require("../../chat/sockets/chat.socket");
  const { sendChatPushNotifications } = require("../../services/push-notification.service");

  async function sendTo(user) {
    const recipient = String(user._id);
    const conversation = await createConversation(actor, { type: "direct", memberIds: [recipient] });
    const clientMessageId = createHash("sha256").update(notice._id + ":" + recipient).digest("hex");
    const result = await createMessage(actor, {
      conversationId: conversation.id, content: greetingText(notice, user), clientMessageId,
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
    await markProcessed(user._id);
  }

  let firstError;
  for (const user of users) {
    try {
      await sendTo(user);
    } catch (error) {
      firstError ||= error;
      logger.warn("ops.notice_recipient_failed", {
        channel: notice.channel, id: notice._id, recipientId: String(user._id),
        errorMessage: error.message,
      });
    }
  }
  if (firstError) throw firstError;
}

async function deliverPendingNotices(io, now = new Date()) {
  const claimedUntil = new Date(now.getTime() + 5 * 60_000);
  const notice = await Notice.findOneAndUpdate(
    { finishedAt: null, nextAttemptAt: { $lte: now } },
    { $set: { nextAttemptAt: claimedUntil }, $inc: { attempts: 1 } },
    { sort: { nextAttemptAt: 1 }, new: true },
  ).lean();
  if (!notice) return;
  const claim = { _id: notice._id, nextAttemptAt: claimedUntil };
  try {
    if (notice.validOn && !isGreetingDate(now, notice.validOn)) {
      await Notice.updateOne(claim, { $set: { failed: true, finishedAt: now } });
      return;
    }
    const greeting = notice.channel === "morning";
    const batch = greeting ? notice.recipients.slice(0, 40) : notice.recipients;
    await deliverNotice(io, notice, batch,
      (id) => Notice.updateOne(claim, { $pull: { recipients: id } }));
    const hasMore = greeting && batch.length < notice.recipients.length;
    await Notice.updateOne(claim, {
      $pull: { recipients: { $in: batch } },
      $set: hasMore ? { nextAttemptAt: new Date(), attempts: 0 } : { finishedAt: new Date() },
    });
  } catch (error) {
    logger.warn("ops.notice_delivery_failed", { channel: notice.channel, id: notice._id, errorMessage: error.message });
    const failed = notice.attempts >= 12;
    await Notice.updateOne(claim, { $set: failed
      ? { failed, finishedAt: new Date() }
      : { nextAttemptAt: new Date(Date.now() + 60_000) },
    });
  }
}

module.exports = { enqueueNotice, enqueueGreeting, greetingResults, greetingText, listRecipients, setRecipients, deliverPendingNotices };
