const mongoose = require("mongoose");
const { withWorkerLease } = require("../ops/ops-worker-lock");
const { createBackup } = require("./backup.service");
const { enqueueNotice } = require("../ops/ops-notice.service");

const timeZone = "Africa/Cairo";
const slotHour = 17;
const clock = new Intl.DateTimeFormat("en-GB", {
  timeZone, year: "numeric", month: "numeric", day: "numeric",
  hour: "numeric", minute: "numeric", second: "numeric", hourCycle: "h23",
});
const arabicDate = new Intl.DateTimeFormat("ar-EG", {
  timeZone, dateStyle: "medium", timeStyle: "short",
});

function cairoParts(date) {
  return Object.fromEntries(clock.formatToParts(date).map(({ type, value }) => [type, Number(value)]));
}

function nextBusinessBackup(now = new Date()) {
  const local = cairoParts(now);
  const wallTime = Date.UTC(local.year, local.month - 1, local.day + Number(local.hour >= slotHour), slotHour);
  // Resolve the offset at the chosen local date so DST changes do not move 17:00.
  let instant = wallTime;
  for (let pass = 0; pass < 3; pass++) {
    const parts = cairoParts(new Date(instant));
    const displayed = Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour, parts.minute, parts.second);
    const difference = wallTime - displayed;
    if (!difference) break;
    instant += difference;
  }
  return new Date(instant);
}

const jobSchema = new mongoose.Schema({
  _id: String,
  kind: { type: String, enum: ["requested", "nightly"] },
  status: { type: String, enum: ["scheduled", "running", "completed", "failed"] },
  scheduledAt: Date,
  nextAttemptAt: Date,
  requestedBy: mongoose.Schema.Types.ObjectId,
  startedAt: Date,
  finishedAt: Date,
  noticeQueuedAt: Date,
  archiveName: String,
  archiveSize: Number,
  failure: String,
  runToken: String,
}, { timestamps: true });
jobSchema.index({ status: 1, nextAttemptAt: 1, scheduledAt: 1 });
const Job = mongoose.model("ScheduledBackupJob", jobSchema);

function publicJob(job) {
  if (!job) return null;
  return { id: job._id, kind: job.kind, status: job.status,
    scheduledAt: job.scheduledAt, startedAt: job.startedAt, finishedAt: job.finishedAt,
    localSchedule: arabicDate.format(job.scheduledAt), timeZone,
    archiveName: job.archiveName, archiveSize: job.archiveSize, failure: job.failure,
  };
}

async function queueBackup(kind, actorId, now = new Date()) {
  const scheduledAt = kind === "requested"
    ? nextBusinessBackup(now)
    : new Date(Math.floor(now.getTime() / 60_000) * 60_000);
  const key = kind + ":" + scheduledAt.toISOString();
  const original = {
    kind, scheduledAt, nextAttemptAt: scheduledAt, status: "scheduled",
    requestedBy: mongoose.isValidObjectId(actorId) ? actorId : null,
  };
  const job = await Job.findOneAndUpdate(
    { _id: key }, { $setOnInsert: original }, { new: true, upsert: true },
  ).lean().catch((error) => {
    if (error.code !== 11000) throw error;
    return Job.findById(key).lean();
  });
  return publicJob(job);
}

async function latestRequestedBackup() {
  const pending = await Job.findOne({ kind: "requested", status: { $in: ["running", "scheduled"] } })
    .sort({ scheduledAt: 1 }).lean();
  return publicJob(pending || await Job.findOne({ kind: "requested" }).sort({ scheduledAt: -1 }).lean());
}

function describeFailure(error) {
  if (error.code === "ENOSPC") return "مساحة القرص غير كافية لإنشاء النسخة الاحتياطية.";
  if (error.code === "EACCES" || error.code === "EPERM") return "الخادم لا يملك صلاحية الكتابة في مجلد النسخ الاحتياطي.";
  return ({
    database: "تعذّر تصدير بيانات قاعدة البيانات.",
    archive: "تعذّر ضغط البيانات والملفات داخل الأرشيف.",
    verification: "تعذّر التحقق من سلامة الأرشيف.",
    storage: "تعذّر حفظ الأرشيف في مساحة التخزين.",
  })[error.backupStage] || "تعذّر إنشاء النسخة. راجع سجل عمليات الخادم.";
}

async function queueFinishedNotices() {
  const jobs = await Job.find({ finishedAt: { $ne: null }, noticeQueuedAt: null })
    .sort({ finishedAt: 1 }).limit(10).lean();
  for (const job of jobs) {
    const end = arabicDate.format(job.finishedAt);
    const size = new Intl.NumberFormat("ar-EG", { maximumFractionDigits: 1 }).format((job.archiveSize || 0) / 1024 ** 2);
    const text = job.status === "completed"
      ? "اكتمل النسخ الاحتياطي للنظام وتم التحقق من سلامة الأرشيف.\nوقت الانتهاء: " + end +
        " بتوقيت القاهرة.\nالملف: " + job.archiveName + "\nالحجم: " + size + " ميجابايت."
      : "فشل النسخ الاحتياطي للنظام.\nالوقت: " + end + " بتوقيت القاهرة.\nالسبب: " + job.failure;
    await enqueueNotice("backup", "backup:" + job._id, text);
    await Job.updateOne({ _id: job._id, noticeQueuedAt: null }, { $set: { noticeQueuedAt: new Date() } });
  }
}

function emitBackupJobUpdated(io) {
  io?.to("admin:backups").emit("backup_job_updated", {});
}

async function runDueBackup({ afterNightly, onStateChanged, now = new Date(), archive = createBackup } = {}) {
  await queueFinishedNotices();
  const due = await Job.exists({ status: { $in: ["scheduled", "running"] }, nextAttemptAt: { $lte: now } });
  if (!due) return null;
  return withWorkerLease("backup", async (runToken) => {
    const job = await Job.findOneAndUpdate(
      { status: { $in: ["scheduled", "running"] }, nextAttemptAt: { $lte: now } },
      { $set: { status: "running", startedAt: now, runToken } },
      { sort: { scheduledAt: 1 }, new: true },
    ).lean();
    if (!job) return null;
    const notify = () => {
      if (job.kind === "requested") onStateChanged?.();
    };
    notify();
    const activeJob = { _id: job._id, runToken };
    let result;
    try {
      const stamp = job.scheduledAt.toISOString().replace(/[.:-]/g, "").replace("T", "_");
      result = await archive({ id: job.requestedBy || null, role: "admin" }, {
        archiveName: "backup_" + job.kind + "_" + stamp + ".zip",
      });
    } catch (error) {
      if (error.statusCode === 409) {
        const deferred = await Job.updateOne(activeJob, { $set: {
          status: "scheduled", nextAttemptAt: new Date(Date.now() + 60_000),
        } });
        if (deferred.matchedCount) notify();
        return null;
      }
      const logger = require("../../utils/logger");
      logger.error("ops.backup_job_failed", { id: job._id, message: error.message });
      const failed = await Job.updateOne(activeJob, { $set: {
        status: "failed", finishedAt: new Date(), failure: describeFailure(error),
      } });
      if (failed.matchedCount) notify();
      await queueFinishedNotices();
      return null;
    }
    const completed = await Job.updateOne(activeJob, { $set: {
      status: "completed", finishedAt: new Date(), archiveName: result.name, archiveSize: result.size,
    } });
    if (completed.matchedCount === 0) return null;
    notify();
    await queueFinishedNotices();
    if (job.kind === "nightly" && afterNightly) await afterNightly();
    return result;
  });
}

module.exports = { nextBusinessBackup, queueBackup, latestRequestedBackup, runDueBackup, emitBackupJobUpdated };
