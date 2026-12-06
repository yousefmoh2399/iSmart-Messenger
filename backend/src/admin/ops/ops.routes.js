const express = require("express");
const { body, param, query } = require("express-validator");
const { requireAuth } = require("../../middleware/auth.middleware");
const validateRequest = require("../../middleware/validate.middleware");
const asyncHandler = require("../../utils/async-handler");
const ApiError = require("../../utils/api-error");
const logger = require("../../utils/logger");
const { logAuditEvent } = require("../../chat/services/audit.service");
const { listRecipients, setRecipients } = require("./ops-notice.service");
const { healthStatus } = require("./ops-health.service");

const router = express.Router();

router.use(requireAuth, (req, res, next) => {
  next(req.user.role === "admin" ? undefined : new ApiError(403, "هذه الإعدادات متاحة لأدمن النظام فقط."));
});

router.get("/health", asyncHandler(async (req, res) => {
  res.json({ data: await healthStatus() });
}));

router.get("/:channel/recipients", [
  param("channel").isIn(["backup", "health"]),
  query("q").optional().isString().isLength({ max: 80 }),
], validateRequest, asyncHandler(async (req, res) => {
  res.json({ data: await listRecipients(req.params.channel, { query: req.query.q }) });
}));

router.put("/:channel/recipients", [
  param("channel").isIn(["backup", "health"]),
  body("recipients").isArray({ max: 50 }),
  body("recipients.*").isMongoId(),
], validateRequest, asyncHandler(async (req, res) => {
  await setRecipients(req.params.channel, req.body.recipients);
  await logAuditEvent({
    actorId: req.user.id,
    action: "admin.ops.recipients.updated",
    entityType: "ops-notice-channel",
    entityId: req.params.channel,
    payload: { recipients: req.body.recipients },
  }).catch((error) => logger.warn("ops.recipients_audit_failed", { message: error.message }));
  res.status(204).end();
}));

module.exports = router;
