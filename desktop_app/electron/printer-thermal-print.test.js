const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { registerPrintIpcHandlers } = require("./printing/register_print_ipc_handlers");

test("HTML thermal test opens the system printer dialog when requested", async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "ismart-thermal-print-"));
  let handler;
  let htmlArguments;
  registerPrintIpcHandlers({
    ipcMain: { handle(name, fn) { if (name === "print:base64") handler = fn; } },
    pdfPrintService: {},
    htmlPrintService: async (...args) => {
      htmlArguments = args;
      return { success: true, executionState: "submitted" };
    },
    openPdfPreview: async () => {},
    app: { getPath: () => root },
    downloadFileAndValidate: async () => {},
    loggerOverride: { info() {}, warn() {}, error() {} },
  });

  try {
    const html = "<!doctype html><html><body>Thermal receipt test</body></html>";
    const result = await handler({}, {
      base64: Buffer.from(html).toString("base64"),
      fileName: "thermal_test.html",
      mimeType: "text/html",
      printerName: "SNMP advertised name",
      showPrintDialog: true,
    });
    assert.equal(result.success, true);
    assert.equal(htmlArguments[1], null);
    assert.equal(htmlArguments[2].jobId, undefined);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
