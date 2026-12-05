const express = require("express");
const rateLimit = require("express-rate-limit");
const { body, param, query } = require("express-validator");
const { requireAuth, requireUpdateAuth, optionalAuth } = require("../../middleware/auth.middleware");
const asyncHandler = require("../../utils/async-handler");
const { platforms, requireSupportedVersion } = require("./version-policy.service");
const validateRequest = require("../../middleware/validate.middleware");
const { createRateLimitStore } = require("../../config/rate-limit-store");
const {
  heartbeatDevice,
  reportTaskState,
  downloadReleaseArtifact,
  downloadWindowsPolicyArtifact,
  checkMobileUpdates,
  listAuthenticatedBranchPeers,
} = require("./update.controller");

const router = express.Router();

const updateClientLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 120,
  standardHeaders: true,
  legacyHeaders: false,
  store: createRateLimitStore("rl:update_client:"),
  passOnStoreError: true,
  keyGenerator: (req) => {
    const deviceUid = String(req.body?.deviceUid || "")
      .trim()
      .slice(0, 160);
    return deviceUid ? `device:${deviceUid}` : `device_ip:${req.ip}`;
  },
  message: {
    message: "طلبات التحديث كثيرة جدًا. برجاء الإبطاء قليلًا.",
  },
});

const updateProgressLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 3000,
  standardHeaders: true,
  legacyHeaders: false,
  store: createRateLimitStore("rl:update_progress:"),
  passOnStoreError: true,
  keyGenerator: (req) => {
    const deviceUid = String(req.body?.deviceUid || "")
      .trim()
      .slice(0, 160);
    return `${req.params.taskId || "task"}:${deviceUid || req.ip}`;
  },
  message: {
    success: false,
    message: "Progress updates are arriving too quickly.",
  },
});

router.get(
  "/releases/:id/download",
  optionalAuth,
  [param("id").isMongoId().withMessage("معرّف الإصدار غير صالح.")],
  validateRequest,
  downloadReleaseArtifact,
);

router.get(
  "/version-policy/windows/download/:id",
  updateClientLimiter,
  [param("id").isMongoId()],
  validateRequest,
  downloadWindowsPolicyArtifact,
);

router.get(
  "/version-policy/:platform",
  updateClientLimiter,
  [param("platform").isIn(platforms), query("version").optional().isString()],
  validateRequest,
  asyncHandler(async (req, res) => {
    res.set("Cache-Control", "no-store");
    await requireSupportedVersion({
      platform: req.params.platform,
      appVersion: req.query.version,
    });
    res.status(204).end();
  }),
);

router.post(
  "/devices/heartbeat",
  requireUpdateAuth,
  updateClientLimiter,
  [
    body("deviceUid")
      .isString()
      .trim()
      .notEmpty()
      .withMessage("معرّف الجهاز مطلوب."),
    body("deviceName").optional().isString(),
    body("hostName").optional().isString(),
    body("branchCode").optional().isString(),
    body("channel").optional().isString(),
    body("platform")
      .optional()
      .isIn([
        "desktop_windows",
        "mobile_android",
        "desktop",
        "windows",
        "desktop_electron",
        "electron",
      ]),
    body("appVersion").optional().isString(),
    body("osName").optional().isString(),
    body("osVersion").optional().isString(),
    body("architecture").optional().isString(),
    body("localIp").optional().isString(),
    body("connectionStatus")
      .optional()
      .isIn(["online", "idle", "meeting", "lunch", "offline"]),
    body("capabilities").optional().isObject(),
  ],
  validateRequest,
  heartbeatDevice,
);

router.post(
  "/tasks/:taskId/progress",
  requireUpdateAuth,
  updateProgressLimiter,
  [
    param("taskId").isMongoId().withMessage("معرّف المهمة غير صالح."),
    body("deviceUid")
      .isString()
      .trim()
      .notEmpty()
      .withMessage("معرّف الجهاز مطلوب."),
    body("status")
      .isIn([
        "pending",
        "acknowledged",
        "downloading",
        "installing",
        "completed",
        "failed",
        "cancelled",
      ])
      .withMessage("حالة المهمة غير صالحة."),
    body("progress").optional().isInt({ min: 0, max: 100 }),
    body("message").optional().isString(),
    body("connectionStatus")
      .optional()
      .isIn(["online", "idle", "meeting", "lunch", "offline"]),
  ],
  validateRequest,
  reportTaskState,
);

router.post(
  "/mobile/check",
  requireUpdateAuth,
  updateClientLimiter,
  [
    body("deviceUid")
      .isString()
      .trim()
      .notEmpty()
      .withMessage("معرّف الجهاز مطلوب."),
    body("currentVersion").optional().isString(),
    body("branchCode").optional().isString(),
    body("channel").optional().isString(),
  ],
  validateRequest,
  checkMobileUpdates,
);

router.get(
  "/branch-peers",
  requireAuth,
  [
    query("branchCode").optional().isString(),
    query("userId").optional().isMongoId(),
    query("includeSelf").optional().isIn(["true", "false"]),
  ],
  validateRequest,
  listAuthenticatedBranchPeers,
);

module.exports = router;
