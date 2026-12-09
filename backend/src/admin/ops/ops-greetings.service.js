const mongoose = require("mongoose");
const ApiError = require("../../utils/api-error");
const { withWorkerLease } = require("./ops-worker-lock");
const { enqueueGreeting, greetingResults } = require("./ops-notice.service");
const { morning, occasions, signature } = require("./ops-greeting-templates");

const clock = new Intl.DateTimeFormat("en-CA", {
  timeZone: "Africa/Cairo", year: "numeric", month: "2-digit", day: "2-digit",
  hour: "2-digit", hourCycle: "h23",
});
const sendHour = 10;
const samples = morning.slice(0, 6).map((text) => text.replaceAll("{name}", "أحمد"));

const scheduleSchema = new mongoose.Schema({
  _id: String,
  active: Boolean,
  occasionDate: String,
  sendDate: String,
  leadDays: Number,
  lastRunId: String,
  lastQueuedDate: String,
}, { timestamps: true });
scheduleSchema.index({ active: 1, sendDate: 1 });
const Schedule = mongoose.model("OpsGreetingSchedule", scheduleSchema);

function cairoClock(value) {
  const parts = Object.fromEntries(clock.formatToParts(value).map(({ type, value }) => [type, value]));
  return { date: parts.year + "-" + parts.month + "-" + parts.day, hour: Number(parts.hour) };
}

function shiftDate(date, days) {
  const value = new Date(date + "T00:00:00.000Z");
  value.setUTCDate(value.getUTCDate() + days);
  return value.toISOString().slice(0, 10);
}

function validDate(value) {
  if (typeof value !== "string" || !/^20\d{2}-\d{2}-\d{2}$/.test(value)) return false;
  const date = new Date(value + "T00:00:00.000Z");
  return Number.isFinite(date.getTime()) && date.toISOString().startsWith(value + "T");
}

function nextFixedDate(monthDay, leadDays, now) {
  const earliest = now.hour < sendHour ? now.date : shiftDate(now.date, 1);
  const year = Number(earliest.slice(0, 4));
  const next = year + "-" + monthDay;
  return shiftDate(next, -leadDays) >= earliest ? next : (year + 1) + "-" + monthDay;
}

function isMorningDate(date) {
  const day = new Date(date + "T00:00:00.000Z").getUTCDay();
  return day >= 0 && day <= 4;
}

async function listGreetingSchedules(now = new Date()) {
  const local = cairoClock(now);
  const schedules = await Schedule.find().lean();
  const byCode = new Map(schedules.map((row) => [row._id, row]));
  const results = await greetingResults(schedules.map((row) => row.lastRunId).filter(Boolean));
  return { morning: { variantCount: morning.length, samples }, today: local.date,
    firstSendDate: local.hour < sendHour ? local.date : shiftDate(local.date, 1), occasions:
    Object.entries(occasions).map(([code, [title, monthDay, defaultLead, text]]) => {
      const row = byCode.get(code);
      return {
        code, title, text: text + signature, annual: Boolean(monthDay),
        active: row?.active === true, occasionDate: row?.occasionDate,
        leadDays: row?.leadDays ?? defaultLead, sendDate: row?.sendDate,
        suggestedDate: monthDay ? nextFixedDate(monthDay, row?.leadDays ?? defaultLead, local) : null,
        lastQueuedDate: row?.lastQueuedDate,
        lastResult: results.get(row?.lastRunId) || null,
        missed: row?.active === true && row.sendDate < local.date && !monthDay,
      };
    }),
  };
}

async function saveGreetingSchedule(code, { active, occasionDate, leadDays }, now = new Date()) {
  if (!Object.hasOwn(occasions, code)) throw new ApiError(404, "المناسبة غير موجودة.");
  const [, monthDay] = occasions[code];
  const local = cairoClock(now);
  let fields = { active };
  if (active) {
    if (!Number.isInteger(leadDays) || leadDays < 0 || leadDays > 7 ||
        !validDate(occasionDate) || Number(occasionDate.slice(0, 4)) > Number(local.date.slice(0, 4)) + 5 ||
        (monthDay && occasionDate.slice(5) !== monthDay)) {
      throw new ApiError(400, "راجع تاريخ المناسبة وعدد الأيام قبل الإرسال.");
    }
    const sendDate = shiftDate(occasionDate, -leadDays);
    if (sendDate < local.date || (sendDate === local.date && local.hour >= sendHour)) {
      throw new ApiError(400, "اختَر موعد إرسال مستقبليًا الساعة ١٠ صباحًا بتوقيت القاهرة.");
    }
    fields = { active, occasionDate, sendDate, leadDays };
  }
  const saved = await withWorkerLease("greeting-schedules", async () => {
    await Schedule.updateOne({ _id: code }, { $set: fields }, { upsert: true });
    return true;
  });
  if (!saved) throw new ApiError(409, "الجدول قيد التحديث. أعد المحاولة بعد لحظات.");
}

async function enqueueScheduledGreetings(now = new Date()) {
  const local = cairoClock(now);
  if (local.hour < sendHour) return;
  await withWorkerLease("greeting-schedules", async () => {
    if (isMorningDate(local.date)) {
      await enqueueGreeting("morning:" + local.date, {
        variants: morning,
        validOn: local.date,
        eligibleConfig: (config) => {
          const changed = cairoClock(config.updatedAt || new Date(0));
          return changed.date < local.date || changed.hour < sendHour;
        },
      });
    }
    const due = await Schedule.find({ active: true, sendDate: { $lte: local.date } }).lean();
    for (const row of due) {
      const [, monthDay, , text] = occasions[row._id];
      let fields = {};
      if (row.sendDate === local.date) {
        const id = "occasion:" + row._id + ":" + row.occasionDate;
        await enqueueGreeting(id, { broadcast: true, text: text + signature });
        fields = { lastRunId: id, lastQueuedDate: local.date };
      }
      if (monthDay) {
        const next = nextFixedDate(monthDay, row.leadDays, local);
        fields = { ...fields, occasionDate: next, sendDate: shiftDate(next, -row.leadDays) };
      } else if (row.sendDate === local.date) {
        fields.active = false;
      }
      if (Object.keys(fields).length) await Schedule.updateOne({ _id: row._id }, { $set: fields });
    }
  });
}

module.exports = { cairoClock, shiftDate, validDate, nextFixedDate, isMorningDate,
  listGreetingSchedules, saveGreetingSchedule, enqueueScheduledGreetings };
