const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

test("a clicked chat toast emits its route and generic toasts still focus the window", async () => {
  const source = fs.readFileSync(path.join(__dirname, "main.js"), "utf8");
  const start = source.indexOf("const activeChatToasts =");
  const end = source.indexOf('ipcMain.handle("audio:play-asset"', start);
  assert.ok(start >= 0 && end > start);

  const actions = [];
  let toast;
  let handler;
  let focusCount = 0;
  class Notification extends EventEmitter {
    static isSupported() { return true; }
    show() { toast = this; }
    close() { this.emit("close"); }
  }
  vm.runInNewContext(source.slice(start, end), {
    ipcMain: { handle: (_, callback) => { handler = callback; } },
    APP_NAME: "iSmart Messenger",
    Notification, setTimeout, clearTimeout,
    mainWindow: { isFocused: () => true },
    sendTrayAction: (action) => actions.push(action),
    showMainWindow: () => focusCount++,
  });
  const conversationId = "66f000000000000000000001";
  const recipientId = "66f000000000000000000002";
  await handler(null, { chatTarget: { conversationId, recipientId } });
  toast.emit("click");
  assert.deepEqual(actions, [`chat-notification:${recipientId}:${conversationId}`]);

  await handler(null, { title: "File saved" });
  toast.emit("click");
  assert.equal(focusCount, 1);
  assert.equal(actions.length, 1);
});

test("preload holds a notification route until Flutter registers its listener", () => {
  const source = fs.readFileSync(path.join(__dirname, "preload.js"), "utf8");
  const eventStart = source.indexOf("const pendingTrayActions =", 0);
  const eventEnd = source.indexOf('ipcRenderer.on("updater-progress"', eventStart);
  const readyStart = source.indexOf("  markTrayActionReady: () => {");
  const readyEnd = source.indexOf("  getDeviceInfo:", readyStart);
  assert.ok(eventStart >= 0 && eventEnd > eventStart);
  assert.ok(readyStart >= 0 && readyEnd > readyStart);

  let trayListener;
  const dispatched = [];
  class CustomEvent {
    constructor(type, options) { this.type = type; this.detail = options.detail; }
  }
  const context = {
    ipcRenderer: { on: (name, callback) => { if (name === "tray-action") trayListener = callback; } },
    window: { dispatchEvent: (event) => dispatched.push(event.detail) },
    CustomEvent,
  };
  const readyMethod = source.slice(readyStart, readyEnd).trim().replace(/,$/, "");
  vm.runInNewContext(
    `${source.slice(eventStart, eventEnd)}\nconst bridge = { ${readyMethod} }; globalThis.markReady = bridge.markTrayActionReady;`,
    context,
  );

  trayListener(null, "chat-notification:user:conversation");
  assert.deepEqual(dispatched, []);
  context.markReady();
  assert.deepEqual(dispatched, ["chat-notification:user:conversation"]);
  trayListener(null, "settings");
  assert.deepEqual(dispatched, ["chat-notification:user:conversation", "settings"]);
});
