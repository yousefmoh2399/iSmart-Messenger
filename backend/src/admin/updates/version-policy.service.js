const mongoose = require("mongoose");
const ApiError = require("../../utils/api-error");
const UpdateDevice = require("./device.model");

const platforms = ["windows", "android", "ios"];
const VersionPolicy = mongoose.model("ClientVersionPolicy", new mongoose.Schema({
  _id: { type: String, enum: platforms },
  minimumVersion: { type: String, required: true },
  downloadUrl: { type: String, required: true },
  blockUnknown: { type: Boolean, default: false },
}, { timestamps: true }));

const cacheTtlMs = 10_000;
const reportedVersions = new WeakMap();
let snapshot;

function getVersionPolicies() {
  if (!snapshot || snapshot.expiresAt <= Date.now()) {
    const entry = { expiresAt: Date.now() + cacheTtlMs };
    entry.read = VersionPolicy.find({}).lean().then(
      (rows) => new Map(rows.map(({ _id, minimumVersion, downloadUrl, blockUnknown }) => [
        _id, { platform: _id, minimumVersion, downloadUrl, blockUnknown },
      ])),
    ).catch((error) => {
      if (snapshot === entry) snapshot = undefined;
      throw error;
    });
    snapshot = entry;
  }
  return snapshot.read;
}

function parseVersion(value) {
  const match = /^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})(-[\w.-]+)?(?:\+[\w.-]+)?$/
    .exec(String(value || "").trim());
  return match && { parts: match.slice(1, 4).map(Number), prerelease: Boolean(match[4]) };
}

function validatePolicy({ minimumVersion, downloadUrl, blockUnknown }) {
  const version = String(minimumVersion || "").trim();
  if (!parseVersion(version) || !/^\d+\.\d+\.\d+$/.test(version)) {
    throw new ApiError(400, "أدخل رقم إصدار ثابت مثل 1.2.3.");
  }
  let url;
  try {
    url = new URL(downloadUrl);
  } catch (_) {
    throw new ApiError(400, "أدخل رابط تحديث صالحًا يبدأ بـ HTTPS.");
  }
  if (url.protocol !== "https:" || url.username || url.password || url.href.length > 2000) {
    throw new ApiError(400, "أدخل رابط تحديث صالحًا يبدأ بـ HTTPS.");
  }
  return { minimumVersion: version, downloadUrl: url.href, blockUnknown: blockUnknown === true };
}

async function setVersionPolicy(platform, input) {
  if (!platforms.includes(platform)) throw new ApiError(400, "منصة التحديث غير مدعومة.");
  const policy = input.enabled === true ? validatePolicy(input) : null;
  if (policy) {
    await VersionPolicy.updateOne({ _id: platform }, { $set: policy }, { upsert: true });
  } else {
    await VersionPolicy.deleteOne({ _id: platform });
  }
  snapshot = undefined;
  return policy ? { platform, ...policy } : null;
}

function getVersionBlock(policies, client, role) {
  if (role === "admin") return null;
  const policy = policies.get(client?.platform);
  if (!policy) return null;
  const current = parseVersion(client.appVersion);
  if (!current) return policy.blockUnknown ? policy : null;
  const minimum = parseVersion(policy.minimumVersion);
  const difference = current.parts.map((part, index) => part - minimum.parts[index])
    .find((part) => part !== 0) ?? 0;
  return difference < 0 || (difference === 0 && current.prerelease) ? policy : null;
}

async function findVersionBlock(policies, client, role) {
  if (role === "admin" || !policies.has(client?.platform)) return null;
  const registryPlatform = {
    windows: "desktop_windows",
    android: "mobile_android",
  }[client.platform];
  // Older releases report their version in the updater heartbeat instead of login.
  if (!parseVersion(client.appVersion) && registryPlatform &&
      client.userId && client.deviceUid && client.deviceUid !== "unknown") {
    if (!reportedVersions.has(policies)) reportedVersions.set(policies, new Map());
    const versions = reportedVersions.get(policies);
    const key = JSON.stringify([client.userId, client.deviceUid, registryPlatform]);
    if (!versions.has(key)) {
      const lookup = UpdateDevice.findOne({
        deviceUid: client.deviceUid,
        lastKnownUserId: client.userId,
        platform: registryPlatform,
      }).select("appVersion").lean().exec().then((device) => device?.appVersion)
        .catch((error) => {
          versions.delete(key);
          throw error;
        });
      versions.set(key, lookup);
    }
    return getVersionBlock(policies, { ...client, appVersion: await versions.get(key) }, role);
  }
  return getVersionBlock(policies, client, role);
}

function versionBlockError(policy) {
  return new ApiError(
    426,
    `نسخة التطبيق قديمة. حدّث إلى الإصدار ${policy.minimumVersion} أو أحدث للمتابعة.\n${policy.downloadUrl}`,
    { code: "APP_UPDATE_REQUIRED", ...policy },
  );
}

async function requireSupportedVersion(client, role) {
  if (role === "admin" || !platforms.includes(client?.platform)) return;
  let block;
  try {
    block = await findVersionBlock(await getVersionPolicies(), client, role);
  } catch (error) {
    throw new ApiError(503, "تعذّر التحقق من إصدار التطبيق. حاول مرة أخرى.", {
      cause: error.name,
    });
  }
  if (block) throw versionBlockError(block);
}

function findClientSession(user, deviceUid) {
  if (!deviceUid || !Array.isArray(user.refreshSessions)) return null;
  return user.refreshSessions.find((session) => session?.deviceUid === deviceUid);
}

module.exports = {
  platforms, getVersionPolicies, setVersionPolicy, getVersionBlock,
  findVersionBlock, versionBlockError, requireSupportedVersion, findClientSession,
};
