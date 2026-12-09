const fs = require("fs");

function createServerAddressStore(filePath) {
  function read() {
    let raw;
    try {
      raw = fs.readFileSync(filePath, "utf8");
    } catch (error) {
      if (error.code === "ENOENT") return undefined;
      throw error;
    }
    const { address } = JSON.parse(raw);
    if (address === null || typeof address === "string") return address;
    throw new Error("Invalid saved server address.");
  }

  function write(address) {
    if (address !== null) {
      const url = new URL(address);
      if (!["http:", "https:"].includes(url.protocol) || url.username ||
          url.password || url.search || url.hash) {
        throw new Error("Invalid server address.");
      }
    }
    const pendingFile = `${filePath}.tmp`;
    fs.writeFileSync(pendingFile, JSON.stringify({ address }), "utf8");
    fs.renameSync(pendingFile, filePath);
  }

  return { read, write };
}

module.exports = { createServerAddressStore };
