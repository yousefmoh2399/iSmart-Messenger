const mongoose = require("mongoose");

const pushDeviceSchema = new mongoose.Schema(
  {
    userId: {
      type: mongoose.Schema.Types.ObjectId,
      ref: "User",
      required: true,
      index: true,
    },
    token: {
      type: String,
      required: true,
      trim: true,
      unique: true,
      index: true,
    },
    platform: {
      type: String,
      enum: ["android", "ios", "unknown"],
      default: "unknown",
      index: true,
    },
    deviceId: {
      type: String,
      default: null,
      trim: true,
      index: true,
    },
    deviceName: {
      type: String,
      default: null,
      trim: true,
    },
    appVersion: {
      type: String,
      default: null,
      trim: true,
    },
    groupNotificationToneId: {
      type: String,
      enum: ["default", "chime", "alert", "silent"],
      default: null,
    },
    notificationToneId: {
      type: String,
      enum: ["default", "chime", "alert", "silent"],
      default: "default",
      trim: true,
      index: true,
    },
    // Android channel chosen on the device (e.g. a phone ringtone channel).
    androidChannelId: { type: String, default: null, trim: true },
    groupAndroidChannelId: { type: String, default: null, trim: true },
    // iOS cannot use arbitrary phone tones; this selects the system sound.
    iosSystemSound: { type: Boolean, default: false },
    groupIosSystemSound: { type: Boolean, default: false },
    isActive: {
      type: Boolean,
      default: true,
      index: true,
    },
    isLoggedOut: {
      type: Boolean,
      default: false,
      index: true,
    },
    unreadSinceLogout: {
      type: Number,
      default: 0,
    },
    lastSeenAt: {
      type: Date,
      default: Date.now,
    },
  },
  {
    timestamps: true,
  }
);

pushDeviceSchema.index({ userId: 1, deviceId: 1 });

module.exports = mongoose.model("PushDevice", pushDeviceSchema);
