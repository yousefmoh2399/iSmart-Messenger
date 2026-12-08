"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { isIntranetHost, shouldAcceptInvalidCertificate } = require("./tls-policy");

test("intranet hosts are recognised", () => {
  for (const host of ["10.1.2.3", "172.17.100.253", "192.168.1.10", "127.0.0.1", "localhost", "printer01", "erp.corp", "nas.local", "::1", "fd12:3456::1"]) {
    assert.equal(isIntranetHost(host), true, host);
  }
});

test("public hosts are not intranet", () => {
  for (const host of ["8.8.8.8", "172.32.0.1", "example.com", "accounts.google.com", "2001:4860::8888"]) {
    assert.equal(isIntranetHost(host), false, host);
  }
});

test("invalid certificates are only accepted for intranet or explicitly trusted hosts", () => {
  assert.equal(shouldAcceptInvalidCertificate("https://10.0.0.5:8443/login"), true);
  assert.equal(shouldAcceptInvalidCertificate("https://bank.example.com/"), false);
  assert.equal(shouldAcceptInvalidCertificate("https://api.company.org/", ["api.company.org"]), true);
  assert.equal(shouldAcceptInvalidCertificate("not a url"), false);
});
