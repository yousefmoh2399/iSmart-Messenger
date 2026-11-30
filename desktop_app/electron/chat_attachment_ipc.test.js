const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");
const https = require("node:https");
const os = require("node:os");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const source = fs.readFileSync(path.join(__dirname, "main.js"), "utf8");
const preload = fs.readFileSync(path.join(__dirname, "preload.js"), "utf8");

function sourceBetween(start, stop) {
  const from = source.indexOf(start);
  const to = source.indexOf(stop, from + start.length);
  assert.ok(from >= 0 && to > from);
  return source.slice(from, to);
}

function loadHandlers({ shell, schedule = setTimeout } = {}) {
  const handlers = new Map();
  const active = vm.runInNewContext([
    sourceBetween("ipcMain.handle(\"files:open-local\"", "ipcMain.handle(\"files:get-storage-root\""),
    sourceBetween("const activeDownloadRequests = new Map", "ipcMain.handle(\"files:copy-file\""),
    sourceBetween("function downloadFile(url", "function detectFileType"),
    "activeDownloadRequests",
  ].join("\n"), {
    fs, path, http, https, URL, Date, AbortController, console, process,
    setTimeout: schedule, clearTimeout, shell, mainWindow: null,
    ipcMain: { handle: (name, handler) => handlers.set(name, handler) },
  });
  return { invoke: (name, payload) => handlers.get(name)(null, payload), active };
}

function workFolder(t) {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "ismart-chat-transfer-"));
  t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
  return folder;
}

test("chat file actions use the actual path and leave LAN inbox restrictions separate", async (t) => {
  assert.match(preload, /revealLocalFile: .*"files:reveal-local"/);
  const file = path.join(workFolder(t), "تقرير (1).pdf");
  fs.writeFileSync(file, "example");
  const shown = [];
  const opened = [];
  const { invoke } = loadHandlers({
    shell: { showItemInFolder: (path) => shown.push(path), openPath: async (path) => {
      opened.push(path);
      return "";
    } },
  });
  assert.equal((await invoke("files:reveal-local", { path: file })).success, true);
  assert.equal((await invoke("files:open-local", { path: file })).success, true);
  assert.deepEqual(shown, [file]);
  assert.deepEqual(opened, [file]);
  assert.equal((await invoke("files:reveal-local", { path: file + ".missing" })).success, false);
  assert.equal((await invoke("files:reveal-local", { path: "relative.pdf" })).success, false);
});

test("attachment cache keeps old names accessible without using truncated files", async (t) => {
  const folder = workFolder(t);
  const handlers = new Map();
  vm.runInNewContext([
    sourceBetween("function safeStorageFileName(", "function readSecureStore("),
    sourceBetween('ipcMain.handle("files:get-chat-attachment-path"', 'ipcMain.handle("files:read-chat-archive"'),
  ].join("\n"), {
    fs, path, Buffer,
    crypto: require("node:crypto"),
    localStorageChildPath: () => folder,
    ipcMain: { handle: (name, handler) => handlers.set(name, handler) },
  });
  const payload = { messageId: "original", fileName: "تقرير.pdf", expectedSize: 4 };
  const old = path.join(folder, "original_C__Users_sender_تقرير");
  const current = path.join(folder, "original_تقرير.pdf");
  fs.writeFileSync(old, "abcd");
  fs.writeFileSync(current, "a");
  fs.writeFileSync(path.join(folder, "other_تقرير.pdf"), "xxxx");
  const invoke = (name, options = payload) => handlers.get(name)(null, options);
  assert.equal((await invoke("files:get-chat-attachment-path")).path, old);
  const previous = await invoke("files:read-chat-attachment-cache");
  assert.equal(Buffer.from(previous.base64, "base64").toString(), "abcd");
  await invoke("files:cache-chat-attachment", { ...payload, base64: "YWJjZA==" });
  assert.equal((await invoke("files:get-chat-attachment-path")).path, current);
  assert.equal(fs.readFileSync(old, "utf8"), "abcd");
});

for (const mode of ["streaming", "retry wait"]) {
  test("cancelling during " + mode + " settles IPC and releases the download slot", { timeout: 4000 }, async (t) => {
    const folder = workFolder(t);
    let ready;
    const cancellable = new Promise((resolve) => { ready = resolve; });
    const server = http.createServer((req, res) => {
      if (req.url === "/next") {
        res.writeHead(200, { "content-length": 4 }).end("next");
      } else if (mode === "retry wait") {
        res.writeHead(503, { "retry-after": 5 }).end("wait");
      } else {
        res.writeHead(200, { "content-length": 100, etag: '"download-version"' });
        res.write("partial");
      }
    });
    await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
    t.after(() => { server.closeAllConnections(); server.close(); });
    const base = "http://127.0.0.1:" + server.address().port;
    const { invoke, active } = loadHandlers({ schedule(callback, ms) {
      const timer = setTimeout(callback, ms);
      timer.unref();
      if (mode === "retry wait" && ms >= 6000 && ms < 15000) ready();
      return timer;
    } });
    t.after(() => { for (const controller of active.values()) controller.abort(); });
    const previous = path.join(folder, "previous.pdf");
    fs.writeFileSync(previous, "keep this file");
    const first = invoke("files:download-chat-attachment", {
      url: base + "/first", destinationPath: previous, transferId: "first",
    });
    if (mode === "streaming") {
      const deadline = Date.now() + 1500;
      while (!fs.existsSync(previous + ".part") || !fs.statSync(previous + ".part").size) {
        assert.ok(Date.now() < deadline, "the first transfer did not start streaming");
        await new Promise((resolve) => setTimeout(resolve, 10));
      }
    } else {
      await cancellable;
    }

    assert.equal((await invoke("files:cancel-download", "first")).success, true);
    assert.match((await first).error, /cancelled/i);
    assert.equal(active.has("first"), false);
    assert.equal(fs.readFileSync(previous, "utf8"), "keep this file");

    const nextPath = path.join(folder, "next.pdf");
    const next = await invoke("files:download-chat-attachment", {
      url: base + "/next", destinationPath: nextPath, transferId: "next",
    });
    assert.equal(next.success, true);
    assert.equal(next.path, nextPath);
    assert.equal(fs.readFileSync(nextPath, "utf8"), "next");
  });
}

test("exhausted connection retries preserve a validated partial for the next attempt", async (t) => {
  const folder = workFolder(t);
  const destination = path.join(folder, "branch-test.pdf");
  const etag = '"branch-version"';
  let online = false;
  const ranges = [];
  const server = http.createServer((req, res) => {
    ranges.push([req.headers.range, req.headers["if-range"]]);
    if (!online) {
      req.socket.destroy();
      return;
    }
    res.writeHead(206, {
      etag,
      "content-range": "bytes 4-7/8",
      "content-length": "4",
    }).end("efgh");
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const url = "http://127.0.0.1:" + server.address().port + "/old.pdf";
  fs.writeFileSync(destination + ".part", "abcd");
  fs.writeFileSync(destination + ".part.meta.json", JSON.stringify({ etag, urlKey: url }));
  const { invoke } = loadHandlers({
    schedule(callback, ms) { return setTimeout(callback, ms < 10000 ? 1 : ms); },
  });
  const payload = { url, destinationPath: destination, transferId: "weak-link" };
  const unavailable = await invoke("files:download-chat-attachment", payload);
  assert.equal(unavailable.success, false);
  assert.equal(ranges.length, 4);
  assert.equal(fs.readFileSync(destination + ".part", "utf8"), "abcd");
  online = true;
  const retry = await invoke("files:download-chat-attachment", payload);
  assert.equal(retry.success, true);
  assert.deepEqual(ranges.at(-1), ["bytes=4-", etag]);
  assert.equal(fs.readFileSync(destination, "utf8"), "abcdefgh");
});

test("retrying a stopped attachment resumes the retained partial with If-Range", { timeout: 4000 }, async (t) => {
  const folder = workFolder(t);
  const etag = '"stable"';
  const seenHeaders = [];
  const server = http.createServer((req, res) => {
    seenHeaders.push(req.headers);
    if (req.headers.range) {
      res.writeHead(206, { etag, "content-range": "bytes 2-3/4", "content-length": 2 }).end("cd");
    } else {
      res.writeHead(200, { etag, "content-length": 4 });
      res.write("ab");
    }
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const { invoke, active } = loadHandlers();
  t.after(() => { for (const controller of active.values()) controller.abort(); });
  const url = "http://127.0.0.1:" + server.address().port + "/file";
  const destinationPath = path.join(folder, "resume.pdf");
  const first = invoke("files:download-chat-attachment", { url, destinationPath, transferId: "first" });
  const deadline = Date.now() + 1500;
  const part = destinationPath + ".part";
  while (!fs.existsSync(part) || fs.statSync(part).size !== 2) {
    assert.ok(Date.now() < deadline, "first transfer did not save its partial");
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  await invoke("files:cancel-download", "first");
  assert.equal((await first).success, false);
  const second = await invoke("files:download-chat-attachment", { url, destinationPath, transferId: "second" });
  assert.equal(second.success, true);
  assert.equal(seenHeaders[1].range, "bytes=2-");
  assert.equal(seenHeaders[1]["if-range"], etag);
  assert.equal(fs.readFileSync(destinationPath, "utf8"), "abcd");
});
