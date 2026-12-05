const mongoose = require("mongoose");
const { isIPv4 } = require("node:net");
const ApiError = require("../../utils/api-error");
const UpdateDevice = require("./device.model");
const UpdateRelease = require("./release.model");

const platforms = ["windows", "android", "ios"];
const VersionPolicy = mongoose.model("ClientVersionPolicy", new mongoose.Schema({
  _id: { type: String, enum: platforms },
  minimumVersion: { type: String, required: true },
  downloadUrl: { type: String, required: true },
  releaseId: { type: mongoose.Schema.Types.ObjectId, ref: "UpdateRelease", default: null },
  blockUnknown: { type: Boolean, default: false },
}, { timestamps: true }));

const cacheTtlMs = 10_000;
const reportedVersions = new WeakMap();
let snapshot;

function getVersionPolicies() {
  if (!snapshot || snapshot.expiresAt <= Date.now()) {
    const entry = { expiresAt: Date.now() + cacheTtlMs };
    entry.read = VersionPolicy.find({}).lean().then(
      async (rows) => new Map(await Promise.all(rows.map(async (row) => {
        const policy = {
          platform: row._id,
          minimumVersion: row.minimumVersion,
          downloadUrl: row.downloadUrl,
          blockUnknown: row.blockUnknown,
        };
        if (row.releaseId) {
          policy.releaseId = String(row.releaseId);
          policy.available = Boolean(await findWindowsInstaller(policy.releaseId, policy.minimumVersion));
        }
        return [row._id, policy];
      }))),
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

function isBelowFloor(current, minimum) {
  const difference = current.parts.map((part, index) => part - minimum.parts[index])
    .find((part) => part !== 0) ?? 0;
  return difference < 0 || (difference === 0 && current.prerelease);
}

async function findWindowsInstaller(id, minimumVersion) {
  const release = await UpdateRelease.findById(id).lean();
  const version = parseVersion(release?.version);
  return release?.platform === "desktop_windows" && release.isEnabled !== false &&
    release.packageType !== "delta" && ["exe", "msi"].includes(release.installerKind) &&
    !release.externalDownloadUrl && version && !version.prerelease &&
    !isBelowFloor(version, parseVersion(minimumVersion)) &&
    require("./update.service").releaseHasDownload(release)
    ? release : null;
}

async function validatePolicy(platform, { minimumVersion, downloadUrl, blockUnknown, releaseId }) {
  const version = String(minimumVersion || "").trim();
  if (!parseVersion(version) || !/^\d+\.\d+\.\d+$/.test(version)) {
    throw new ApiError(400, "أدخل رقم إصدار ثابت مثل 1.2.3.");
  }
  if (releaseId) {
    if (platform !== "windows" || !mongoose.isValidObjectId(releaseId) ||
        !await findWindowsInstaller(releaseId, version)) {
      throw new ApiError(400, "اختر مُثبّت Windows مرفوعًا ومفعّلًا بإصدار يساوي الحد الأدنى أو أحدث.");
    }
    return {
      minimumVersion: version,
      releaseId,
      downloadUrl: `/api/updates/version-policy/windows/download/${releaseId}`,
      blockUnknown: blockUnknown === true,
    };
  }
  const invalidLink = "أدخل رابط HTTPS أو رابط HTTP بعنوان IP داخلي.";
  let url;
  try {
    url = new URL(downloadUrl);
  } catch (_) {
    throw new ApiError(400, invalidLink);
  }
  const host = url.hostname;
  const [first, second] = host.split(".").map(Number);
  const privateIpv4 = isIPv4(host) &&
    (first === 10 || (first === 172 && second >= 16 && second <= 31) ||
     (first === 192 && second === 168));
  const allowedProtocol = url.protocol === "https:" ||
    (url.protocol === "http:" && privateIpv4);
  if (!allowedProtocol || url.username || url.password || url.href.length > 2000) {
    throw new ApiError(400, invalidLink);
  }
  return { minimumVersion: version, downloadUrl: url.href, releaseId: null, blockUnknown: blockUnknown === true };
}

async function setVersionPolicy(platform, input) {
  if (!platforms.includes(platform)) throw new ApiError(400, "منصة التحديث غير مدعومة.");
  const policy = input.enabled === true ? await validatePolicy(platform, input) : null;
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
  if (!policy || policy.available === false) return null;
  const current = parseVersion(client.appVersion);
  if (!current) return policy.blockUnknown ? policy : null;
  const minimum = parseVersion(policy.minimumVersion);
  return isBelowFloor(current, minimum) ? policy : null;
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

async function requireWindowsPolicyDownload(id) {
  const policy = (await getVersionPolicies()).get("windows");
  if (policy?.releaseId !== id || !await findWindowsInstaller(id, policy.minimumVersion)) {
    throw new ApiError(404, "مُثبّت Windows غير متاح للتحديث الإجباري.");
  }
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
  requireWindowsPolicyDownload,
};
