const asyncHandler = require("../utils/async-handler");
const ApiError = require("../utils/api-error");
const { getAppSettings } = require("../admin/app-settings/app-settings.service");
const { exportUsersReport } = require("../services/user-export.service");
const {
  batchGenerateBranchUsers,
  DEFAULT_JOB_TEMPLATES,
} = require("../services/user-batch-generator.service");
const { sendChatResponse } = require("../chat/utils/chat-response");
const { sendUploadFile } = require("../utils/send-upload-file");
const {
  createUser,
  listUsers,
  updateUser,
  patchUserStatus,
  resetUserPassword,
  logoutUserAll,
  deleteUser,
  getProfile,
  updateProfile,
  updateUserAvatar,
  getAvatarFilePath,
  registerCurrentPushDevice,
  unregisterCurrentPushDevice,
} = require("../services/user.service");


const exportUsersHandler = asyncHandler(async (req, res) => {
  const { buffer, fileName, contentType } = await exportUsersReport(req.user, {
    format: req.query.format === "pdf" ? "pdf" : "xlsx",
    branchId: req.query.branchId || null,
    departmentId: req.query.departmentId || null,
    role: req.query.role || null,
    status: req.query.status || null,
    search: req.query.search || null,
  });

  res.set({
    "Content-Type": contentType,
    "Content-Disposition": `attachment; filename="${encodeURIComponent(fileName)}"`,
    "Content-Length": buffer.length,
    "Access-Control-Expose-Headers": "Content-Disposition",
  });

  res.status(200).send(buffer);
});

const getUsers = asyncHandler(async (req, res) => {
  const { users, pagination } = await listUsers(req.user, req.query);
  sendChatResponse(res, {
    data: { users, pagination },
    legacy: { users, pagination },
  });
});

const createManagedUser = asyncHandler(async (req, res) => {
  const user = await createUser(req.body, req.user);
  const io = req.app.get("io");
  if (io) {
    io.emit("users_updated", {});
    if (user.isActive === false) {
      io.to(`user:${user.id}`).emit("force_logout", {
        reason: "account_disabled",
      });
    }
  }
  sendChatResponse(res, { status: 201, data: { user }, legacy: { user } });
});

const batchGenerateBranchUsersHandler = asyncHandler(async (req, res) => {
  const result = await batchGenerateBranchUsers(req.user, req.body);
  const io = req.app.get("io");
  if (io) {
    io.emit("users_updated", {});
  }
  sendChatResponse(res, {
    status: 201,
    data: result,
    legacy: result,
  });
});

const getBatchJobTemplatesHandler = asyncHandler(async (req, res) => {
  sendChatResponse(res, {
    data: { templates: DEFAULT_JOB_TEMPLATES },
    legacy: { templates: DEFAULT_JOB_TEMPLATES },
  });
});

const updateManagedUser = asyncHandler(async (req, res) => {
  const user = await updateUser(req.user, req.params.id, req.body);
  const io = req.app.get("io");
  if (io) {
    io.emit("users_updated", {});
    io.emit("user_profile_updated", { user });
    if (req.body?.password) {
      io.to(`user:${req.params.id}`).emit("force_logout", {
        reason: "password_changed",
      });
    }
  }
  sendChatResponse(res, { data: { user }, legacy: { user } });
});

const updateManagedUserStatus = asyncHandler(async (req, res) => {
  const user = await patchUserStatus(
    req.user,
    req.params.id,
    req.body.isActive,
  );
  const io = req.app.get("io");
  if (io) {
    io.emit("users_updated", {});
    io.emit("user_profile_updated", { user });
    if (user.isActive === false) {
      io.to(`user:${req.params.id}`).emit("force_logout", {
        reason: "account_disabled",
      });
    }
  }
  sendChatResponse(res, { data: { user }, legacy: { user } });
});

const resetManagedUserPassword = asyncHandler(async (req, res) => {
  const user = await resetUserPassword(
    req.user,
    req.params.id,
    req.body.password,
  );
  const io = req.app.get("io");
  if (io) {
    io.to(`user:${req.params.id}`).emit("force_logout", {
      reason: "password_reset",
    });
  }
  sendChatResponse(res, { data: { user }, legacy: { user } });
});

const getMyProfile = asyncHandler(async (req, res) => {
  const user = await getProfile(req.user);
  sendChatResponse(res, { data: { user }, legacy: { user } });
});

const updateMyProfile = asyncHandler(async (req, res) => {
  const result = await updateProfile(req.user, {
    ...req.body,
    deviceUid: req.body?.deviceUid || req.user.deviceUid,
  });
  const user = result.user || result;
  const io = req.app.get("io");
  if (io) {
    const publicProfileChanged =
      req.body?.fullName != null || req.body?.jobTitle !== undefined;
    if (publicProfileChanged) {
      io.emit("user_profile_updated", { user });
    } else {
      io.to(`user:${req.user.id}`).emit("user_profile_updated", { user });
    }
    if (req.body?.password) {
      const currentDeviceUid = req.body?.deviceUid || req.user.deviceUid || null;
      io.to(`user:${req.user.id}`).emit("force_logout", {
        reason: "password_changed",
        excludeDeviceUid: currentDeviceUid,
      });
    }
  }
  sendChatResponse(res, {
    data: result.token ? result : { user },
    legacy: result.token ? result : { user },
  });
});

const uploadMyAvatar = asyncHandler(async (req, res) => {
  const user = await updateUserAvatar(req.user, req.file);
  const io = req.app.get("io");
  if (io) {
    io.emit("user_profile_updated", { user });
  }
  sendChatResponse(res, { data: { user }, legacy: { user } });
});

const registerMyPushDevice = asyncHandler(async (req, res) => {
  const device = await registerCurrentPushDevice(req.user, req.body);
  sendChatResponse(res, {
    data: { registered: Boolean(device), device },
    legacy: { registered: Boolean(device), device },
  });
});

const unregisterMyPushDevice = asyncHandler(async (req, res) => {
  const removed = await unregisterCurrentPushDevice(req.user, req.body);
  sendChatResponse(res, {
    data: { removed },
    legacy: { removed },
  });
});

const downloadAvatar = asyncHandler(async (req, res) => {
  const filePath = await getAvatarFilePath(req.params.id);
  const hasVersionBuster = String(req.query?.v || "").trim().length > 0;
  await sendUploadFile(res, filePath, {
    cacheControl: hasVersionBuster
      ? "private, max-age=604800, immutable"
      : "private, max-age=1800",
    disposition: "inline",
    notFoundMessage: "Avatar not found.",
    logLabel: "avatar-download",
  });
});

const logoutUserAllHandler = asyncHandler(async (req, res) => {
  const result = await logoutUserAll(
    req.user,
    req.params.id,
    req.app.get("io"),
  );
  sendChatResponse(res, { data: result });
});

const deleteUserHandler = asyncHandler(async (req, res) => {
  const result = await deleteUser(req.user, req.params.id);
  const io = req.app.get("io");
  if (io) {
    io.emit("users_updated", {});
    io.to(`user:${req.params.id}`).emit("force_logout", {
      reason: "account_deleted",
    });
  }
  sendChatResponse(res, { status: 200, data: result });
});

const deleteMyAccountHandler = asyncHandler(async (req, res) => {
  if (req.user.devicePlatform === "android" && !(await getAppSettings()).allowAndroidSelfDeletion) {
    throw new ApiError(403, "حذف الحساب غير مفعّل. الرجاء التواصل مع مسؤول النظام.");
  }
  const userId = req.user.id || req.user._id;
  const result = await deleteUser(req.user, userId);
  const io = req.app.get("io");
  if (io) {
    io.emit("users_updated", {});
    io.to(`user:${userId}`).emit("force_logout", {
      reason: "account_deleted",
    });
  }
  sendChatResponse(res, {
    status: 200,
    message: "تم حذف الحساب وجميع البيانات المرتبطة به بنجاح.",
    data: result,
  });
});

module.exports = {
  exportUsersHandler,
  getUsers,
  createManagedUser,
  batchGenerateBranchUsersHandler,
  getBatchJobTemplatesHandler,
  updateManagedUser,
  updateManagedUserStatus,
  resetManagedUserPassword,
  logoutUserAllHandler,
  deleteUserHandler,
  deleteMyAccountHandler,
  getMyProfile,
  updateMyProfile,
  uploadMyAvatar,
  registerMyPushDevice,
  unregisterMyPushDevice,
  downloadAvatar,
};
