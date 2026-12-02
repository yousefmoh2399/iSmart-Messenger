const mongoose = require("mongoose");

const receiptSchema = new mongoose.Schema(
  {
    userId: {
      type: mongoose.Schema.Types.ObjectId,
      ref: "User",
      required: true,
    },
    at: {
      type: Date,
      default: Date.now,
    },
  },
  { _id: false },
);

const messageSchema = new mongoose.Schema(
  {
    conversationId: {
      type: mongoose.Schema.Types.ObjectId,
      ref: "Conversation",
      required: true,
      index: true,
    },
    senderId: {
      type: mongoose.Schema.Types.ObjectId,
      ref: "User",
      required: true,
      index: true,
    },
    clientMessageId: {
      type: String,
      default: null,
      trim: true,
      maxlength: 100,
    },
    content: {
      type: String,
      default: "",
      trim: true,
      maxlength: 5000,
    },
    messageType: {
      type: String,
      enum: [
        "text",
        "file",
        "image",
        "pdf",
        "audio",
        "system",
        "poll",
        "gif",
        "checklist",
      ],
      default: "text",
      index: true,
    },
    fileUrl: {
      type: String,
      default: null,
    },
    fileName: {
      type: String,
      default: null,
    },
    fileSize: {
      type: Number,
      default: null,
      min: 0,
    },
    mimeType: {
      type: String,
      default: null,
    },
    storedFilePath: {
      type: String,
      default: null,
    },
    replyToMessageId: {
      type: mongoose.Schema.Types.ObjectId,
      ref: "Message",
      default: null,
      index: true,
    },
    seenBy: {
      type: [receiptSchema],
      default: [],
    },
    deliveredTo: {
      type: [receiptSchema],
      default: [],
    },
    lastNudgedAt: Date,
    hiddenFor: [{ type: mongoose.Schema.Types.ObjectId, ref: "User" }],
    isDeleted: {
      type: Boolean,
      default: false,
      index: true,
    },
    deletedAt: {
      type: Date,
      default: null,
    },
    metadata: {
      type: mongoose.Schema.Types.Mixed,
      default: null,
    },
    isScheduled: {
      type: Boolean,
      default: false,
      index: true,
    },
    scheduledFor: {
      type: Date,
      default: null,
      index: true,
    },
  },
  {
    timestamps: true,
  },
);

messageSchema.index({ conversationId: 1, createdAt: -1 });
messageSchema.index({ conversationId: 1, isDeleted: 1, createdAt: -1 });
messageSchema.index({ conversationId: 1, isDeleted: 1, "deliveredTo.userId": 1 });
messageSchema.index(
  { senderId: 1, clientMessageId: 1 },
  {
    unique: true,
    partialFilterExpression: { clientMessageId: { $type: "string" } },
  },
);

module.exports = mongoose.model("Message", messageSchema);
