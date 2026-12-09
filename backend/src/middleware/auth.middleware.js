const jwt = require("jsonwebtoken");
const { allowQueryTokens, jwtSecret } = require("../config/env");
const User = require("../models/user.model");
const ApiError = require("../utils/api-error");
const asyncHandler = require("../utils/async-handler");
const { getEffectivePermissionsForUser } = require("../chat/services/role.service");
const { requireSupportedVersion, findClientSession, versionFromElectronAgent } =
  require("../admin/updates/version-policy.service");

function resolveTokenVersion(value) {
  return Number.isInteger(value) && value > 0 ? value : 1;
}

const AUTH_USER_PROJECTION =
  "_id username role permissionOverrides fullName departmentId departmentIds branchId branchCode isOnline presenceStatus isActive avatarUrl lastSeen lastActiveAt maxAttachmentSizeMB tokenVersion +refreshSessions";

function buildUserPayload(user, permissions, deviceUid = null) {
  return {
    id: user._id.toString(),
    username: user.username,
    role: user.role,
    fullName: user.fullName,
    departmentId: user.departmentId ? user.departmentId.toString() : null,
    departmentIds: Array.isArray(user.departmentIds)
      ? user.departmentIds.map((entry) => entry.toString())
      : user.departmentId
        ? [user.departmentId.toString()]
        : [],
    branchId: user.branchId ? user.branchId.toString() : null,
    branchCode: String(user.branchCode || 'main')
      .trim()
      .toUpperCase(),
    isOnline: Boolean(user.isOnline),
    presenceStatus:
      user.presenceStatus || (user.isOnline ? 'online' : 'offline'),
    isActive: user.isActive !== false,
    avatarUrl: normalizeMediaUrl(user.avatarUrl),
    lastSeen: user.lastSeen,
    lastActiveAt: user.lastActiveAt || null,
    maxAttachmentSizeMB: user.maxAttachmentSizeMB,
    tokenVersion: resolveTokenVersion(user.tokenVersion),
    deviceUid: deviceUid || null,
    devicePlatform: deviceUid
      ? user.refreshSessions?.find((session) => session.deviceUid === deviceUid)?.platform ?? null
      : null,
    permissions,
  };
}

function isDeviceSessionRevoked(user, tokenDeviceUid) {
  if (!tokenDeviceUid || tokenDeviceUid === 'unknown') {
    return false;
  }
  const sessions = Array.isArray(user?.refreshSessions)
    ? user.refreshSessions
    : [];
  if (!sessions.length) {
    return false;
  }
  return !sessions.some((s) => s && s.deviceUid === tokenDeviceUid);
}

async function authenticateRequest(req) {
  const authorizationHeader = req.headers.authorization || '';
  const token = resolveRequestToken(req, authorizationHeader);
  if (!token) {
    return null;
  }

  let payload;
  try {
    payload = jwt.verify(token, jwtSecret);
  } catch (_) {
    return null;
  }

  const user = await User.findById(payload.sub)
    .select(AUTH_USER_PROJECTION)
    .lean();
  if (!user || user.isActive === false) {
    return null;
  }

  if (
    resolveTokenVersion(user.tokenVersion) !==
    resolveTokenVersion(payload.tokenVersion)
  ) {
    return null;
  }

  if (isDeviceSessionRevoked(user, payload.did)) {
    return null;
  }

  const permissions = await getEffectivePermissionsForUser(user);
  return buildUserPayload(user, permissions, payload.did || null);
}

const optionalAuth = asyncHandler(async (req, res, next) => {
  try {
    req.user = await authenticateRequest(req);
  } catch (_) {
    req.user = null;
  }
  next();
});

const authenticated = ({ allowOutdatedClient = false } = {}) => asyncHandler(async (req, res, next) => {
  const authorizationHeader = req.headers.authorization || '';
  const token = resolveRequestToken(req, authorizationHeader);

  if (!token) {
    throw new ApiError(401, 'Authentication required.');
  }

  let payload;
  try {
    payload = jwt.verify(token, jwtSecret);
  } catch (error) {
    throw new ApiError(401, 'Invalid or expired token.');
  }

  const user = await User.findById(payload.sub)
    .select(AUTH_USER_PROJECTION)
    .lean();
  if (!user) {
    throw new ApiError(401, 'User no longer exists.');
  }

  if (
    resolveTokenVersion(user.tokenVersion) !==
    resolveTokenVersion(payload.tokenVersion)
  ) {
    throw new ApiError(401, 'Token version mismatch. Please login again.');
  }

  if (isDeviceSessionRevoked(user, payload.did)) {
    throw new ApiError(401, 'Session expired. Please login again.');
  }

  if (user.isActive === false) {
    throw new ApiError(403, 'This account is inactive.');
  }

  if (!allowOutdatedClient) {
    const session = findClientSession(user, payload.did);
    const electronVersion = versionFromElectronAgent(req.headers["user-agent"]);
    const platform = electronVersion ? "windows" : session?.platform;
    const appVersion = electronVersion || req.headers["x-app-version"];
    await requireSupportedVersion(
      platform && {
        platform,
        appVersion: appVersion || session?.appVersion,
        deviceUid: session?.deviceUid,
        userId: user._id,
      },
    );
  }

  const permissions = await getEffectivePermissionsForUser(user);
  req.user = buildUserPayload(user, permissions, payload.did || null);

  next();
});

const requireAuth = authenticated();
const requireUpdateAuth = authenticated({ allowOutdatedClient: true });

module.exports = {
  AUTH_USER_PROJECTION,
  requireAuth,
  requireUpdateAuth,
  optionalAuth,
  authenticateRequest,
  buildUserPayload,
};

function resolveRequestToken(req, authorizationHeader) {
  if (authorizationHeader.startsWith("Bearer ")) {
    return authorizationHeader.slice(7);
  }

  if (req.method !== "GET" && req.method !== "HEAD") {
    return null;
  }
  if (!allowQueryTokens) {
    return null;
  }

  const queryToken = req.query.accessToken || req.query.token;
  if (Array.isArray(queryToken)) {
    return queryToken[0] || null;
  }
  return queryToken || null;
}

function normalizeMediaUrl(value) {
  if (!value) {
    return null;
  }
  try {
    const parsed = new URL(value);
    return `${parsed.pathname}${parsed.search || ""}${parsed.hash || ""}`;
  } catch (_) {
    return value;
  }
}
