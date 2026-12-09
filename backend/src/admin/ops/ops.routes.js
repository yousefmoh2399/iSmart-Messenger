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
const { listGreetingSchedules, saveGreetingSchedule } = require("./ops-greetings.service");

const router = express.Router();

router.use(requireAuth, (req, res, next) => {
  next(req.user.role === "admin" ? undefined : new ApiError(403, "هذه الإعدادات متاحة لأدمن النظام فقط."));
});

router.get("/health", asyncHandler(async (req, res) => {
  res.json({ data: await healthStatus() });
}));

router.get("/greetings", asyncHandler(async (_req, res) => {
  res.json({ data: await listGreetingSchedules() });
}));

router.put("/greetings/occasions/:code", [
  param("code").isString().isLength({ max: 32 }),
  body("active").isBoolean().toBoolean(),
  body("occasionDate").optional().isString(),
  body("leadDays").optional().isInt({ min: 0, max: 7 }).toInt(),
], validateRequest, asyncHandler(async (req, res) => {
  const { active, occasionDate, leadDays } = req.body;
  await saveGreetingSchedule(req.params.code, { active, occasionDate, leadDays });
  await logAuditEvent({
    actorId: req.user.id,
    action: "admin.ops.greeting_schedule.updated",
    entityType: "ops-greeting-schedule",
    entityId: req.params.code,
    payload: { active, occasionDate, leadDays },
  }).catch((error) => logger.warn("ops.greeting_schedule_audit_failed", { message: error.message }));
  res.status(204).end();
}));

router.get("/:channel/recipients", [
  param("channel").isIn(["backup", "health", "morning"]),
  query("q").optional().isString().isLength({ max: 80 }),
], validateRequest, asyncHandler(async (req, res) => {
  res.json({ data: await listRecipients(req.params.channel, { query: req.query.q }) });
}));

router.put("/:channel/recipients", [
  param("channel").isIn(["backup", "health", "morning"]),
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
