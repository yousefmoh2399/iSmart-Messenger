const { test } = require("node:test");
const assert = require("node:assert/strict");

const {
  cairoClock, isMorningDate, nextFixedDate, shiftDate, validDate,
} = require("../src/admin/ops/ops-greetings.service");
const { greetingText } = require("../src/admin/ops/ops-notice.service");
const { morning, occasions } = require("../src/admin/ops/ops-greeting-templates");

test("the morning slot follows Cairo winter and summer time and skips Friday and Saturday", () => {
  assert.deepEqual(cairoClock(new Date("2026-12-06T08:00:00Z")), { date: "2026-12-06", hour: 10 });
  assert.deepEqual(cairoClock(new Date("2026-07-02T07:00:00Z")), { date: "2026-07-02", hour: 10 });
  for (const day of [6, 7, 8, 9, 10]) assert.equal(isMorningDate("2026-12-" + String(day).padStart(2, "0")), true);
  for (const day of [11, 12]) assert.equal(isMorningDate("2026-12-" + day), false);
});

test("occasion lead days cross year boundaries and repeat after the 10 AM cutoff", () => {
  assert.equal(shiftDate("2027-01-01", -1), "2026-12-31");
  assert.equal(nextFixedDate("01-01", 1, { date: "2026-12-31", hour: 9 }), "2027-01-01");
  assert.equal(nextFixedDate("01-01", 1, { date: "2026-12-31", hour: 10 }), "2028-01-01");
  assert.equal(validDate("2028-02-29"), true);
  assert.equal(validDate("2027-02-29"), false);
  assert.equal(occasions.ramadan[2], 1);
  assert.equal(occasions.fitr[2], 2);
  assert.equal(occasions.adha[2], 2);
});

test("morning messages use a consistent per-recipient sample and retain literal names", () => {
  assert.equal(morning.length, 36);
  assert.equal(new Set(morning).size, morning.length);
  const user = { _id: "recipient", fullName: "أحمد $&" };
  const daily = { _id: "morning:2026-12-06", variants: morning };
  assert.match(greetingText(daily, user), /أحمد \$&/);
  assert.match(greetingText(daily, user), /المهندس يوسف، مطوّر التطبيق/);
  assert.equal(greetingText(daily, user), greetingText(daily, user));
  assert.ok(new Set(Array.from({ length: 20 }, (_, index) =>
    greetingText({ ...daily, _id: "morning:" + index }, user))).size > 10);
});
