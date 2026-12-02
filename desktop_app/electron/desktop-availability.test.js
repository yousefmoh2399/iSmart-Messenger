const { EventEmitter } = require("node:events");
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { createDesktopAvailability } = require("./desktop-availability");

test("Windows installer includes the desktop availability module", () => {
  assert.ok(require("./package.json").build.files.includes("desktop-availability.js"));
});

test("screen lock and sleep override an active Windows session", () => {
  const monitor = new EventEmitter();
  const changes = [];
  let systemState = "active";
  monitor.getSystemIdleState = (threshold) => {
    assert.equal(threshold, 300);
    return systemState;
  };
  const availability = createDesktopAvailability(monitor, () => {
    changes.push(availability.isAvailable());
  });

  assert.equal(availability.isAvailable(), true);
  monitor.emit("lock-screen");
  monitor.emit("suspend");
  monitor.emit("resume");
  assert.equal(availability.isAvailable(), false);
  monitor.emit("unlock-screen");
  assert.equal(availability.isAvailable(), true);
  assert.deepEqual(changes, [false, true]);

  systemState = "idle";
  assert.equal(availability.isAvailable(), false);
  systemState = "locked";
  assert.equal(availability.isAvailable(), false);
});
