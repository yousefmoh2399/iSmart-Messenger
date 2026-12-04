const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const { sendUploadFile } = require("../src/utils/send-upload-file");

function mockResponse() {
  return {
    statusCode: null,
    setHeader() {},
    status(code) { this.statusCode = code; return this; },
    setTimeout() {},
    json() {},
  };
}

test("upload storage reports missing files separately from an unreachable mount", async (t) => {
  t.mock.method(console, "warn", () => {});
  const access = t.mock.method(fs, "stat", async () => {
    throw Object.assign(new Error("unreachable"), { code: "EHOSTUNREACH" });
  });
  const unreachable = mockResponse();
  await sendUploadFile(unreachable, "avatars/example.jpg");
  assert.equal(unreachable.statusCode, 503);

  access.mock.mockImplementation(async () => {
    throw Object.assign(new Error("missing"), { code: "ENOENT" });
  });
  const missing = mockResponse();
  await sendUploadFile(missing, "avatars/example.jpg");
  assert.equal(missing.statusCode, 404);
});

test("an unreachable client during sendFile does not receive a second response", async (t) => {
  t.mock.method(console, "warn", () => {});
  t.mock.method(fs, "stat", async () => ({isFile: () => true, ino: 1n, size: 2n, mtimeNs: 3n, ctimeNs: 4n}));
  const res = mockResponse();
  res.sendFile = (_path, callback) => {
    res.socket = { destroyed: true };
    callback(Object.assign(new Error("write EHOSTUNREACH"), { code: "EHOSTUNREACH" }));
  };

  await sendUploadFile(res, "avatars/example.jpg");
  assert.equal(res.statusCode, null);
});

test("network errors after the client disconnects do not flood warning logs", async (t) => {
  const warnings = [];
  t.mock.method(console, "warn", (...args) => warnings.push(args));
  t.mock.method(fs, "stat", async () => ({isFile: () => true, ino: 1n, size: 2n, mtimeNs: 3n, ctimeNs: 4n}));
  const res = mockResponse();
  res.req = { aborted: false };
  res.socket = { destroyed: true };
  res.sendFile = (_path, callback) => {
    callback(Object.assign(new Error("write EHOSTUNREACH"), {
      code: "EHOSTUNREACH",
      syscall: "write",
    }));
  };

  await sendUploadFile(res, "avatars/example.jpg");
  assert.equal(warnings.length, 0);
  assert.equal(res.statusCode, null);
});

test("network errors with a live response socket remain visible for diagnosis", async (t) => {
  const warnings = [];
  t.mock.method(console, "warn", (...args) => warnings.push(args));
  t.mock.method(fs, "stat", async () => ({isFile: () => true, ino: 1n, size: 2n, mtimeNs: 3n, ctimeNs: 4n}));
  const res = mockResponse();
  res.req = { aborted: false };
  res.socket = { destroyed: false };
  res.destroyed = false;
  res.headersSent = false;
  res.writableEnded = false;
  res.sendFile = (_path, callback) => {
    callback(Object.assign(new Error("write ENETUNREACH"), {
      code: "ENETUNREACH",
      syscall: "write",
    }));
  };

  await sendUploadFile(res, "avatars/example.jpg");
  assert.equal(warnings.length, 1);
  assert.match(warnings[0][0], /network unreachable while serving file/);
  assert.equal(res.statusCode, 503);
});

test("If-Range resumes an unchanged file and restarts a replaced file", async (t) => {
  const express = require("express");
  const os = require("node:os");
  const path = require("node:path");
  const env = require("../src/config/env");
  const directory = await fs.mkdtemp(path.join(os.tmpdir(), "ismart-range-"));
  const previousRoot = env.uploadDir;
  env.uploadDir = directory;
  const file = path.join(directory, "attachment.pdf");
  const app = express();
  app.get("/attachment", (_req, res) => sendUploadFile(res, "attachment.pdf"));
  const { attachmentBaseName, attachmentContentType } = require("../src/chat/services/chat-attachment.service");
  const legacyMessage = {
    fileName: "C__Users_sender_Documents_تقرير",
    mimeType: "application/octet-stream",
    storedFilePath: "C:\\old-server\\uploads\\attachment.pdf",
  };
  for (const disposition of ["inline", "attachment"]) {
    app.get("/legacy-" + disposition, (_req, res) => sendUploadFile(res, legacyMessage.storedFilePath, {
      contentType: attachmentContentType(legacyMessage),
      fileName: attachmentBaseName(legacyMessage.fileName),
      disposition,
    }));
  }
  const server = app.listen(0, "127.0.0.1");
  t.after(async () => {
    await new Promise((resolve) => server.close(resolve));
    env.uploadDir = previousRoot;
    await fs.rm(directory, { recursive: true, force: true });
  });
  await new Promise((resolve) => server.once("listening", resolve));
  const url = "http://127.0.0.1:" + server.address().port + "/attachment";
  await fs.writeFile(file, "abcd");
  const first = await fetch(url);
  const etag = first.headers.get("etag");
  assert.match(etag, /^"[^"]+"$/);
  await first.text();
  const headers = { Range: "bytes=2-", "If-Range": etag };
  const partial = await fetch(url, { headers });
  assert.equal(partial.status, 206);
  assert.equal(await partial.text(), "cd");

  for (const disposition of ["inline", "attachment"]) {
    const legacy = await fetch(url.replace("/attachment", "/legacy-" + disposition));
    assert.equal(legacy.status, 200);
    assert.equal(legacy.headers.get("etag"), etag);
    assert.equal(legacy.headers.get("content-type"), "application/pdf");
    assert.equal(decodeURIComponent(legacy.headers.get("content-disposition")),
      disposition + '; filename="C__Users_sender_Documents_تقرير.pdf"');
    assert.equal(await legacy.text(), "abcd");
  }

  const replacementFile = path.join(directory, "replacement");
  await fs.writeFile(replacementFile, "wxyz");
  await fs.rename(replacementFile, file);
  const replacement = await fetch(url, { headers });
  assert.equal(replacement.status, 200);
  assert.notEqual(replacement.headers.get("etag"), etag);
  assert.equal(await replacement.text(), "wxyz");
});
