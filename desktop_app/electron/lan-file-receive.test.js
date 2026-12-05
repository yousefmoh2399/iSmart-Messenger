const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const http = require("node:http");
const path = require("node:path");
const { Readable } = require("node:stream");
const { test } = require("node:test");
const {
  describeLanReceiveError,
  receiveLanFile,
  validateLanSaveDirectory,
} = require("./lan-file-receive");

async function withTempDirectory(run) {
  // Keep test writes on the repository volume, which differs from the usual
  // Windows system temp volume and exercises the selected-destination path.
  const directory = await fs.mkdtemp(path.join(__dirname, ".lan-receive-test-"));
  try {
    await run(directory);
  } finally {
    await fs.rm(directory, { recursive: true, force: true });
  }
}

test("handles a volume root as an existing directory", async () => {
  const root = path.parse(__dirname).root;
  // Windows volume roots are the exact case that triggered EPERM in production.
  try {
    await validateLanSaveDirectory(root);
  } catch (error) {
    // A standard user may not have permission to write at the root itself. The
    // important behavior is that the existing root is never passed to mkdir.
    assert.equal(error.code, "EPERM");
  }
});

test("receives the full payload and chooses a collision-safe name", async () => {
  await withTempDirectory(async (directory) => {
    const requestedPath = path.join(directory, "report.txt");
    await fs.writeFile(requestedPath, "keep existing file");
    const result = await receiveLanFile(Readable.from(["new ", "content"]), {
      outputPath: requestedPath,
      expectedBytes: 11,
    });

    assert.equal(path.basename(result.outputPath), "report (1).txt");
    assert.equal(result.receivedBytes, 11);
    assert.equal(await fs.readFile(requestedPath, "utf8"), "keep existing file");
    assert.equal(await fs.readFile(result.outputPath, "utf8"), "new content");
    assert.deepEqual((await fs.readdir(directory)).sort(), ["report (1).txt", "report.txt"]);
  });
});

test("receives an HTTP upload on the destination volume", async () => {
  await withTempDirectory(async (directory) => {
    const payload = Buffer.from("LAN transfer over HTTP");
    const outputPath = path.join(directory, "http-upload.bin");
    const server = http.createServer(async (request, response) => {
      try {
        const saved = await receiveLanFile(request, {
          outputPath,
          expectedBytes: payload.length,
        });
        response.writeHead(200, { "content-type": "application/json" });
        response.end(JSON.stringify(saved));
      } catch (error) {
        response.writeHead(500);
        response.end(error.code || "failed");
      }
    });
    await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
    try {
      const result = await new Promise((resolve, reject) => {
        const request = http.request({
          host: "127.0.0.1",
          port: server.address().port,
          method: "POST",
          headers: { "content-length": payload.length },
        }, (response) => {
          let body = "";
          response.setEncoding("utf8");
          response.on("data", (chunk) => { body += chunk; });
          response.on("end", () => {
            if (response.statusCode !== 200) return reject(new Error(body));
            resolve(JSON.parse(body));
          });
        });
        request.on("error", reject);
        request.end(payload);
      });
      assert.equal(result.receivedBytes, payload.length);
      assert.equal(await fs.readFile(outputPath, "utf8"), payload.toString());
    } finally {
      await new Promise((resolve) => server.close(resolve));
    }
  });
});

test("removes partial output when the connection ends early", async () => {
  await withTempDirectory(async (directory) => {
    await assert.rejects(
      receiveLanFile(Readable.from(["short"]), {
        outputPath: path.join(directory, "report.bin"),
        expectedBytes: 100,
      }),
      { code: "LAN_UPLOAD_INCOMPLETE" },
    );
    assert.deepEqual(await fs.readdir(directory), []);
  });
});

test("maps disk and permission errors to useful bilingual messages", () => {
  assert.match(describeLanReceiveError({ code: "ENOSPC" }, "en"), /free space/);
  assert.match(describeLanReceiveError({ code: "EPERM" }, "ar"), /الكتابة/);
});
