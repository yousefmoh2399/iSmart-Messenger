const test = require("node:test");
const assert = require("node:assert/strict");
const { mapPrinter, hasPrinterIdentity } = require("../src/printers/services/snmp-printer.service");
const { mergeExtendedDetails } = require("../src/printers/services/printer-web-detail.service");

const TABLES = {
  hrDeviceDescr: {}, hrPrinterStatus: {}, hrPrinterDetectedErrorState: {},
  markerLifeCount: {}, suppliesDescription: {}, suppliesMaxCapacity: {},
  suppliesLevel: {}, prtMarkerColorantValue: {}, alertSeverity: {}, alertDescription: {},
};

test("printer counters distinguish missing SNMP readings from a real zero", () => {
  const missing = mapPrinter("10.0.0.4", {
    scalars: { "1.3.6.1.2.1.1.1.0": "HP LaserJet MFP" },
    tables: structuredClone(TABLES),
  });
  assert.equal(missing.counterAvailability.totalPages, false);

  const actualZero = mapPrinter("10.0.0.4", {
    scalars: { "1.3.6.1.2.1.1.1.0": "HP LaserJet MFP" },
    tables: {
      ...structuredClone(TABLES),
      markerLifeCount: { "1.3.6.1.2.1.43.10.2.1.4.1.1": 0 },
    },
  });
  assert.equal(actualZero.counters.totalPages, 0);
  assert.equal(actualZero.counterAvailability.totalPages, true);
  assert.equal(actualZero.counterSource, "snmp-printer-mib");
});

test("a printer identified by system description is accepted without optional printer tables", () => {
  assert.equal(hasPrinterIdentity({
    scalars: { "1.3.6.1.2.1.1.1.0": "Epson TM-T20III Receipt Printer" },
    tables: structuredClone(TABLES),
  }), true);
});

test("web details keep absent counters unknown and preserve a measured zero", () => {
  const base = {
    counters: { totalPages: 0, monoPages: 0, duplexPages: 0 },
    counterAvailability: { totalPages: false, monoPages: false, duplexPages: false },
    counterSource: "snmp-unavailable",
    maintenance: {},
    tonerLevels: {},
    status: "online",
  };
  const absent = mergeExtendedDetails(base, { usage: {}, product: {} });
  assert.equal(absent.counterAvailability.totalPages, false);

  const measuredZero = mergeExtendedDetails(base, {
    usage: { engineTotalPages: 0 },
    product: {},
  });
  assert.equal(measuredZero.counters.totalPages, 0);
  assert.equal(measuredZero.counterAvailability.totalPages, true);
  assert.equal(measuredZero.counterSource, "printer-web");
});
