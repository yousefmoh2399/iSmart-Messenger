const express = require("express");
const { body, param, query } = require("express-validator");
const { requireAuth } = require("../../middleware/auth.middleware");
const asyncHandler = require("../../utils/async-handler");
const ApiError = require("../../utils/api-error");
const logger = require("../../utils/logger");
const { logAuditEvent } = require("../../chat/services/audit.service");
const {
  platforms, getVersionPolicies, setVersionPolicy, getExactVersionRules,
  listObservedVersions, saveExactVersionRule, sharedReplacementFor, getVersionBlock,
} = require("./version-policy.service");
const { requirePermission } = require("../../middleware/permission.middleware");
const validateRequest = require("../../middleware/validate.middleware");
const { releaseUpload } = require("./release-upload");
const {
  listManagedDevices,
  toggleManagedDevice,
  createManagedRelease,
  listManagedReleases,
  patchManagedRelease,
  removeManagedRelease,
  createManagedUpdateJob,
  listManagedUpdateJobs,
  getManagedUpdateJob,
  cancelManagedUpdateJob,
  cancelAllManagedUpdates,
} = require("./update.controller");

const router = express.Router();

router.use(requireAuth, requirePermission("canManageUpdates"));

function requireSystemAdmin(req, res, next) {
  next(req.user.role === "admin" ? undefined : new ApiError(403, "Permission denied."));
}

router.get("/version-policies", requireSystemAdmin, asyncHandler(async (req, res) => {
  const policies = await getVersionPolicies();
  res.json({ data: { policies: [...policies.values()] } });
}));

router.get("/version-rules", requireSystemAdmin, asyncHandler(async (req, res) => {
  const [byPlatform, observed, floors] = await Promise.all([
    getExactVersionRules(), listObservedVersions(), getVersionPolicies(),
  ]);
  const withState = (rule) => ({
    ...rule,
    effectiveBlocked: Boolean(getVersionBlock(floors, {
      platform: rule.platform, appVersion: rule.version,
    }, byPlatform)),
  });
  res.json({ data: {
    rules: [...byPlatform.values()].flatMap((rules) => [...rules.values()]).map(withState),
    observed: observed.map(withState),
    floors: [...floors.values()],
    replacements: platforms.map((platform) => sharedReplacementFor(platform, floors, byPlatform))
      .filter(Boolean),
  } });
}));

router.put(
  "/version-rules/:platform/:version",
  requireSystemAdmin,
  [
    param("platform").isIn(platforms),
    param("version").isString().isLength({ min: 1, max: 40 }),
    body("blocked").optional().isBoolean().toBoolean(),
    body("minimumVersion").optional().isString(),
    body("downloadUrl").optional().isString(),
    body("releaseId").optional().isMongoId(),
  ],
  validateRequest,
  asyncHandler(async (req, res) => {
    const rule = await saveExactVersionRule(req.params.platform, req.params.version, req.body);
    await logAuditEvent({
      actorId: req.user.id,
      action: req.body.blocked === undefined ? "updates.version_rule.registered" :
        req.body.blocked ? "updates.version_rule.blocked" : "updates.version_rule.allowed",
      entityType: "client_version_rule",
      entityId: `${rule.platform}:${rule.version}`,
      payload: rule,
    }).catch((error) => logger.error("updates.version_rule.audit_failed", { message: error.message }));
    res.json({ data: { rule } });
  }),
);

router.put(
  "/version-policies/:platform",
  requireSystemAdmin,
  [
    param("platform").isIn(platforms),
    body("enabled").isBoolean().toBoolean(),
    body("blockUnknown").optional().isBoolean().toBoolean(),
    body("floorEnabled").optional().isBoolean().toBoolean(),
    body("minimumVersion").optional().isString(),
    body("downloadUrl").optional().isString(),
    body("releaseId").optional().isMongoId(),
  ],
  validateRequest,
  asyncHandler(async (req, res) => {
    const policy = await setVersionPolicy(req.params.platform, req.body);
    await logAuditEvent({
      actorId: req.user.id,
      action: policy ? "updates.version_policy.enabled" : "updates.version_policy.disabled",
      entityType: "client_version_policy",
      entityId: req.params.platform,
      payload: policy,
    }).catch((error) => {
      logger.error("updates.version_policy.audit_failed", {
        actorId: req.user.id,
        platform: req.params.platform,
        message: error.message,
      });
    });
    res.json({ data: { policy } });
  }),
);

router.get(
  "/devices",
  [
    query("status")
      .optional()
      .isIn(["all", "online", "offline"]),
    query("platform")
      .optional()
      .isIn(["desktop_windows", "mobile_android"]),
    query("branchCode").optional().isString(),
    query("search").optional().isString(),
    query("page").optional().isInt({ min: 1, max: 100000 }),
    query("limit").optional().isInt({ min: 1, max: 200 }),
  ],
  validateRequest,
  listManagedDevices
);

router.patch(
  "/devices/:id/active",
  [
    param("id").isMongoId().withMessage("معرّف الجهاز غير صالح."),
    body("isActive").isBoolean().withMessage("حالة التفعيل يجب أن تكون true/false."),
  ],
  validateRequest,
  toggleManagedDevice
);

router.get("/releases", listManagedReleases);

router.post(
  "/releases",
  releaseUpload.single("artifact"),
  [
    body("version")
      .isString()
      .trim()
      .notEmpty()
      .withMessage("رقم الإصدار مطلوب."),
    body("buildNumber").optional().isString(),
    body("channel").optional().isString(),
    body("notes").optional().isString(),
    body("mandatory").optional().isBoolean(),
    body("isEnabled").optional().isBoolean(),
    body("silentInstallArgs").optional().isString(),
    body("platform").optional().isIn(["desktop_windows", "mobile_android"]),
    body("installerKind").optional().isIn(["msi", "exe", "zip", "apk", "unknown"]),
    body("packageType").optional().isIn(["full", "delta"]),
    body("packageLayout").optional().isIn(["bundle_zip", "installer", "apk"]),
    body("entryExecutable").optional().isString(),
    body("minSupportedVersion").optional().isString(),
    body("targetArchitecture").optional().isString(),
    body("minWindowsBuild").optional().isString(),
    body("rolloutPercentage").optional().isInt({ min: 1, max: 100 }),
    body("targetType").optional().isIn(["all", "branch", "job_only"]),
    body("targetBranches").optional(),
    body("checksumSha256").optional().isString(),
    body("externalDownloadUrl").optional().isString(),
  ],
  validateRequest,
  createManagedRelease
);

router.patch(
  "/releases/:id",
  [
    param("id").isMongoId().withMessage("معرّف الإصدار غير صالح."),
    body("channel").optional().isString(),
    body("notes").optional().isString(),
    body("mandatory").optional().isBoolean(),
    body("isEnabled").optional().isBoolean(),
    body("silentInstallArgs").optional().isString(),
    body("buildNumber").optional().isString(),
    body("packageType").optional().isIn(["full", "delta"]),
    body("packageLayout").optional().isIn(["bundle_zip", "installer", "apk"]),
    body("entryExecutable").optional().isString(),
    body("minSupportedVersion").optional().isString(),
    body("targetArchitecture").optional().isString(),
    body("minWindowsBuild").optional().isString(),
    body("rolloutPercentage").optional().isInt({ min: 1, max: 100 }),
    body("targetType").optional().isIn(["all", "branch", "job_only"]),
    body("targetBranches").optional(),
  ],
  validateRequest,
  patchManagedRelease
);

router.delete(
  "/releases/:id",
  [param("id").isMongoId().withMessage("معرّف الإصدار غير صالح.")],
  validateRequest,
  removeManagedRelease
);

router.post(
  "/jobs",
  [
    body("releaseId")
      .isMongoId()
      .withMessage("معرّف الإصدار مطلوب."),
    body("targetType")
      .optional()
      .isIn(["all", "branch", "devices"]),
    body("targetBranches").optional().isArray(),
    body("targetDeviceIds").optional().isArray(),
    body("note").optional().isString(),
  ],
  validateRequest,
  createManagedUpdateJob
);

router.get(
  "/jobs",
  [
    query("page").optional().isInt({ min: 1, max: 100000 }),
    query("limit").optional().isInt({ min: 1, max: 200 }),
  ],
  validateRequest,
  listManagedUpdateJobs
);

router.get(
  "/jobs/:id",
  [
    param("id").isMongoId().withMessage("معرّف المهمة غير صالح."),
    query("tasksLimit").optional().isInt({ min: 1, max: 2000 }),
  ],
  validateRequest,
  getManagedUpdateJob
);

router.post(
  "/jobs/:id/cancel",
  [param("id").isMongoId().withMessage("معرّف المهمة غير صالح.")],
  validateRequest,
  cancelManagedUpdateJob
);

router.post("/stop-all", cancelAllManagedUpdates);

module.exports = router;
