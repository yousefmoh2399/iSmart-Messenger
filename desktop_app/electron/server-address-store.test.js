const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { test } = require("node:test");
const { createServerAddressStore } = require("./server-address-store");

test("an HTTPS address survives reopening the desktop store and reset", (t) => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "ismart-server-address-"));
  const file = path.join(directory, "server-address.json");
  t.after(() => {
    fs.rmSync(file, { force: true });
    fs.rmSync(`${file}.tmp`, { force: true });
    fs.rmdirSync(directory);
  });
  const store = createServerAddressStore(file);
  assert.equal(store.read(), undefined);
  store.write("http://172.17.100.253:5000");
  store.write("https://ismartdbacd.dpdns.org");
  const reopened = createServerAddressStore(file);
  assert.equal(reopened.read(), "https://ismartdbacd.dpdns.org");
  assert.throws(() => reopened.write("ftp://server.invalid"));
  assert.equal(reopened.read(), "https://ismartdbacd.dpdns.org");

  reopened.write(null);
  assert.equal(createServerAddressStore(file).read(), null);
});
