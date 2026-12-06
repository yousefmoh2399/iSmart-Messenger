const cron = require("node-cron");
const logger = require("../../utils/logger");
const { listBackups, deleteBackup } = require("./backup.service");
const { queueBackup, runDueBackup, emitBackupJobUpdated } = require("./backup-jobs.service");

let scheduledTask = null;
let workerTimer = null;
let working = false;

const DEFAULT_SCHEDULE = process.env.BACKUP_NIGHTLY_SCHEDULE || "0 2 * * *"; // Daily at 02:00 AM (after 1:00 AM)
const IS_ENABLED = String(process.env.BACKUP_NIGHTLY_ENABLED || "true").toLowerCase() !== "false";
const RETENTION_DAYS = Number(process.env.BACKUP_RETENTION_DAYS || 7);

async function pruneOldBackups(retentionDays) {
  try {
    const cutoffDate = new Date();
    cutoffDate.setDate(cutoffDate.getDate() - retentionDays);

    const backups = await listBackups();
    if (!Array.isArray(backups)) {
      return;
    }

    for (const b of backups) {
      if (b && b.createdAt) {
        const backupDate = new Date(b.createdAt);
        if (backupDate < cutoffDate) {
          logger.info("[BackupScheduler] Pruning old backup past retention", {
            name: b.name,
            createdAt: b.createdAt,
            retentionDays,
          });
          await deleteBackup({ id: null, role: "admin" }, b.name).catch((delErr) => {
            logger.warn("[BackupScheduler] Failed to prune old backup", {
              name: b.name,
              error: delErr.message,
            });
          });
        }
      }
    }
  } catch (err) {
    logger.warn("[BackupScheduler] Backup retention pruning error", {
      error: err.message,
    });
  }
}

async function runNightlyBackup() {
  return queueBackup("nightly", null);
}

function startBackupScheduler(io) {
  if (workerTimer) return;
  async function tick() {
    if (working) return;
    working = true;
    try {
      await runDueBackup({
        afterNightly: () => pruneOldBackups(RETENTION_DAYS),
        onStateChanged: () => emitBackupJobUpdated(io),
      });
    } catch (error) {
      logger.error("ops.backup_worker_failed", { message: error.message });
    } finally {
      working = false;
    }
  }
  workerTimer = setInterval(tick, 15_000);
  workerTimer.unref();
  void tick();
  if (IS_ENABLED) {
    scheduledTask = cron.schedule(DEFAULT_SCHEDULE, () => {
      runNightlyBackup().catch((error) => logger.error("ops.nightly_backup_queue_failed", { message: error.message }));
    });
  }
}

function stopBackupScheduler() {
  clearInterval(workerTimer);
  workerTimer = null;
  scheduledTask?.stop();
  scheduledTask = null;
}

module.exports = {
  startBackupScheduler,
  stopBackupScheduler,
  runNightlyBackup,
};
