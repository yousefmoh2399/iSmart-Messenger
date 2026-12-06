const mongoose = require("mongoose");
const { isIPv4 } = require("node:net");
const ApiError = require("../../utils/api-error");
const UpdateDevice = require("./device.model");
const UpdateRelease = require("./release.model");
const User = require("../../models/user.model");

const platforms = ["windows", "android", "ios"];
const VersionPolicy = mongoose.model("ClientVersionPolicy", new mongoose.Schema({
  _id: { type: String, enum: platforms },
  minimumVersion: { type: String, required: true },
  downloadUrl: { type: String, required: true },
  releaseId: { type: mongoose.Schema.Types.ObjectId, ref: "UpdateRelease", default: null },
  blockUnknown: { type: Boolean, default: false },
  floorEnabled: { type: Boolean, default: true },
  sharedForExact: { type: Boolean, default: false },
}, { timestamps: true }));

const cacheTtlMs = 10_000;
const reportedVersions = new WeakMap();
let snapshot;
let exactSnapshot;

const ExactVersionRules = mongoose.model("ExactClientVersionRules", new mongoose.Schema({
  _id: { type: String, enum: platforms },
  revision: { type: Number, default: 0 },
  rules: [{
    _id: false,
    version: { type: String, required: true },
    blocked: { type: Boolean, default: false },
    allowBelowFloor: { type: Boolean, default: false },
    useSharedReplacement: { type: Boolean, default: false },
    minimumVersion: String,
    downloadUrl: String,
    releaseId: mongoose.Schema.Types.ObjectId,
    updatedAt: Date,
  }],
}));

function getExactVersionRules() {
  if (!exactSnapshot || exactSnapshot.expiresAt <= Date.now()) {
    const entry = { expiresAt: Date.now() + cacheTtlMs };
    entry.read = ExactVersionRules.find({}).lean().then(async (rows) => {
      const floors = await getVersionPolicies();
      const installers = new Map();
      function hasInstaller(rule) {
        if (!rule.releaseId) return true;
        const key = `${rule.releaseId}:${rule.minimumVersion}`;
        if (!installers.has(key)) {
          installers.set(key, findWindowsInstaller(rule.releaseId, rule.minimumVersion).then(Boolean));
        }
        return installers.get(key);
      }
      return new Map(await Promise.all(rows.map(async ({ _id: platform, rules }) => [
        platform,
        new Map(await Promise.all(rules.map(async (stored) => {
          const configured = floors.get(platform);
          const shared = stored.useSharedReplacement || configured?.sharedForExact ? configured : null;
          const rule = shared ? {
            ...stored,
            minimumVersion: shared.minimumVersion,
            downloadUrl: shared.downloadUrl,
            releaseId: shared.releaseId || null,
          } : stored;
          const available = !rule.blocked || (
            shared?.available !== false &&
            rule.version !== rule.minimumVersion &&
            !rules.some((candidate) => candidate.blocked && candidate.version === rule.minimumVersion) &&
            !getVersionBlock(floors, { platform, appVersion: rule.minimumVersion }) &&
            await hasInstaller(rule)
          );
          return [rule.version, { ...rule, platform, available }];
        }))),
      ])));
    }).catch((error) => {
      if (exactSnapshot === entry) exactSnapshot = undefined;
      throw error;
    });
    exactSnapshot = entry;
  }
  return exactSnapshot.read;
}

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
        if (row.floorEnabled === false) policy.floorEnabled = false;
        if (row.sharedForExact === true) policy.sharedForExact = true;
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

function normalizeExactVersion(value) {
  const version = String(value || "").trim();
  return version.length <= 40 && parseVersion(version) ? version.split("+")[0] : null;
}

function versionFromElectronAgent(value) {
  const agent = String(value || "");
  if (!/\bElectron\//i.test(agent)) return null;
  const version = agent.match(/\biSmart[ -]*Messenger(?:-Electron)?\/([^\s;)]+)/i)?.[1];
  return normalizeExactVersion(version) ? version : null;
}

function sharedReplacementFor(platform, floors, exact) {
  const configured = floors.get(platform);
  if (configured?.available !== false && configured?.downloadUrl) return configured;
  const active = [...(exact.get(platform)?.values() || [])]
    .filter((rule) => rule.blocked && rule.available);
  const alternatives = new Map(active.map((rule) => [
    JSON.stringify([rule.minimumVersion, rule.downloadUrl]), rule,
  ]));
  return alternatives.size === 1 ? alternatives.values().next().value : null;
}

async function listObservedVersions() {
  const [sessions, devices] = await Promise.all([
    User.aggregate([
      { $match: { isActive: { $ne: false } } },
      { $unwind: "$refreshSessions" },
      { $match: { "refreshSessions.platform": { $in: platforms },
        "refreshSessions.appVersion": { $type: "string" } } },
      { $group: { _id: { platform: "$refreshSessions.platform", version: "$refreshSessions.appVersion" } } },
    ]),
    UpdateDevice.aggregate([
      { $match: { isActive: true, appVersion: { $type: "string" } } },
      { $group: { _id: { platform: "$platform", version: "$appVersion" } } },
    ]),
  ]);
  const observed = new Map();
  for (const { _id: entry } of [...sessions, ...devices]) {
    const platform = ({ desktop_windows: "windows", mobile_android: "android" })[entry.platform] || entry.platform;
    const version = normalizeExactVersion(entry.version);
    if (version && platforms.includes(platform)) {
      observed.set(`${platform}:${version}`, { platform, version });
    }
  }
  return [...observed.values()];
}

async function saveExactVersionRule(platform, value, input) {
  const version = normalizeExactVersion(value);
  if (!platforms.includes(platform) || !version) {
    throw new ApiError(400, "أدخل رقم إصدار صالحًا مثل 1.2.3.");
  }
  let replacement = null;
  let useSharedReplacement = false;
  if (input.blocked === true) {
    const floors = await getVersionPolicies();
    const defaults = input.minimumVersion ? input :
      sharedReplacementFor(platform, floors, await getExactVersionRules());
    if (!defaults) {
      throw new ApiError(400, "حدّد النسخة البديلة للمنصة أولًا.");
    }
    replacement = await validatePolicy(platform, defaults);
    useSharedReplacement = !input.minimumVersion && floors.get(platform) === defaults;
    delete replacement.blockUnknown;
    const target = replacement.minimumVersion;
    const installer = replacement.releaseId
      ? await findWindowsInstaller(replacement.releaseId, target) : null;
    if (target === version || normalizeExactVersion(installer?.version) === version) {
      throw new ApiError(400, "اختر إصدارًا بديلًا مختلفًا عن الإصدار الموقوف.");
    }
    if (installer) replacement.minimumVersion = normalizeExactVersion(installer.version);
    if (getVersionBlock(floors, { platform, appVersion: replacement.minimumVersion })) {
      throw new ApiError(409, "الإصدار البديل ممنوع بسياسة الحد الأدنى.");
    }
  }
  for (let attempt = 0; attempt < 5; attempt++) {
    const document = await ExactVersionRules.findById(platform).lean();
    const rules = document?.rules || [];
    const current = rules.find((rule) => rule.version === version);
    if (input.blocked === undefined && current) return { ...current, platform };
    const configured = replacement && (await getVersionPolicies()).get(platform);
    if (replacement && rules.some((rule) => rule.blocked &&
        (rule.version === replacement.minimumVersion ||
          (rule.useSharedReplacement || configured?.sharedForExact
            ? configured?.minimumVersion || rule.minimumVersion
            : rule.minimumVersion) === version))) {
      throw new ApiError(409, "يوجد تعارض مع إصدار بديل لقاعدة إيقاف أخرى.");
    }
    const next = { ...current, ...replacement, version,
      blocked: input.blocked === true,
      allowBelowFloor: input.blocked === false, updatedAt: new Date() };
    if (replacement) next.useSharedReplacement = useSharedReplacement;
    const updated = [...rules.filter((rule) => rule.version !== version), next];
    try {
      const result = await ExactVersionRules.updateOne(
        { _id: platform, revision: document?.revision ?? 0 },
        { $inc: { revision: 1 }, $set: { rules: updated } },
        { upsert: !document },
      );
      if (result.modifiedCount || result.upsertedCount) {
        exactSnapshot = undefined;
        return { ...next, platform };
      }
    } catch (error) {
      if (error.code !== 11000) throw error;
    }
  }
  throw new ApiError(409, "تغيّرت قائمة الإصدارات. أعد المحاولة.");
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
    policy.floorEnabled = input.floorEnabled !== false;
    policy.sharedForExact = typeof input.floorEnabled === "boolean";
    if (policy.sharedForExact &&
        (await ExactVersionRules.findById(platform).lean())?.rules.some(
          (rule) => rule.blocked && rule.version === policy.minimumVersion,
        )) {
      throw new ApiError(400, "اسمح للإصدار البديل قبل اختياره.");
    }
    await VersionPolicy.updateOne({ _id: platform }, { $set: policy }, { upsert: true });
  } else {
    await VersionPolicy.deleteOne({ _id: platform });
  }
  snapshot = undefined;
  exactSnapshot = undefined;
  return policy ? { platform, ...policy } : null;
}

function getVersionBlock(policies, client, exact = new Map()) {
  const exactRule = exact.get(client?.platform)?.get(normalizeExactVersion(client?.appVersion));
  if (exactRule?.blocked && exactRule.available) {
    return {
      platform: exactRule.platform,
      blockedVersion: exactRule.version,
      minimumVersion: exactRule.minimumVersion,
      downloadUrl: exactRule.downloadUrl,
      releaseId: exactRule.releaseId ? String(exactRule.releaseId) : null,
    };
  }
  if (exactRule?.allowBelowFloor) return null;
  const policy = policies.get(client?.platform);
  if (!policy || policy.available === false) return null;
  const current = parseVersion(client.appVersion);
  if (!current) return policy.blockUnknown ? policy : null;
  if (policy.floorEnabled === false) return null;
  const minimum = parseVersion(policy.minimumVersion);
  return isBelowFloor(current, minimum) ? policy : null;
}

async function findVersionBlock(policies, client, exact = new Map()) {
  if (!policies.has(client?.platform) && !exact.has(client?.platform)) return null;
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
    return getVersionBlock(policies, { ...client, appVersion: await versions.get(key) }, exact);
  }
  return getVersionBlock(policies, client, exact);
}

function versionBlockError(policy) {
  return new ApiError(
    426,
    (policy.blockedVersion
      ? `الإصدار ${policy.blockedVersion} موقوف. نزّل الإصدار ${policy.minimumVersion} للمتابعة.`
      : `نسخة التطبيق قديمة. حدّث إلى الإصدار ${policy.minimumVersion} أو أحدث للمتابعة.`) +
      `\n${policy.downloadUrl}`,
    { code: "APP_UPDATE_REQUIRED", ...policy },
  );
}

async function requireWindowsPolicyDownload(id) {
  const policy = (await getVersionPolicies()).get("windows");
  const rules = (await getExactVersionRules()).get("windows")?.values() || [];
  const floor = policy && (policy.floorEnabled !== false || policy.blockUnknown) ? policy : null;
  const authorized = [floor, ...rules].find((entry) => entry && String(entry.releaseId) === id &&
    entry.available !== false && entry.blocked !== false);
  if (!authorized || !await findWindowsInstaller(id, authorized.minimumVersion)) {
    throw new ApiError(404, "مُثبّت Windows غير متاح للتحديث الإجباري.");
  }
}

async function requireSupportedVersion(client) {
  if (!platforms.includes(client?.platform)) return;
  let block;
  try {
    const [policies, exact] = await Promise.all([getVersionPolicies(), getExactVersionRules()]);
    block = await findVersionBlock(policies, client, exact);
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
  getExactVersionRules, listObservedVersions, saveExactVersionRule,
  sharedReplacementFor, versionFromElectronAgent,
};
