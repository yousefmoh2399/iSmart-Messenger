"use strict";

/**
 * Decides when an invalid TLS certificate may be accepted.
 *
 * Internal branch servers, printers and appliances commonly use self-signed
 * certificates, so those are allowed. Public internet hosts are not: blindly
 * accepting any certificate would let anyone on the VPN path intercept
 * traffic (MITM).
 */

const net = require("net");

function isPrivateIPv4(host) {
  const parts = host.split(".").map(Number);
  if (parts.length !== 4 || parts.some((p) => !Number.isInteger(p) || p < 0 || p > 255)) {
    return false;
  }
  const [a, b] = parts;
  return (
    a === 10 ||
    a === 127 ||
    (a === 172 && b >= 16 && b <= 31) ||
    (a === 192 && b === 168) ||
    (a === 169 && b === 254) ||
    (a === 100 && b >= 64 && b <= 127) // CGNAT ranges used by some VPNs
  );
}

const INTERNAL_SUFFIXES = [".local", ".lan", ".internal", ".intranet", ".corp", ".home.arpa", ".localhost"];

function isIntranetHost(hostname) {
  const host = String(hostname || "").trim().toLowerCase().replace(/^\[|\]$/g, "");
  if (!host) return false;
  if (host === "localhost") return true;
  if (net.isIPv4(host)) return isPrivateIPv4(host);
  if (net.isIPv6(host)) return host === "::1" || /^f[cd][0-9a-f]{2}:/.test(host) || /^fe80:/.test(host);
  // Single-label names (e.g. "printer01", "erp") only resolve on the LAN.
  if (!host.includes(".")) return true;
  return INTERNAL_SUFFIXES.some((suffix) => host.endsWith(suffix));
}

/**
 * @param {string} url              The URL whose certificate failed.
 * @param {string[]} trustedHosts   Extra hosts the user configured (e.g. the API server).
 */
function shouldAcceptInvalidCertificate(url, trustedHosts = []) {
  let hostname;
  try {
    hostname = new URL(String(url)).hostname.toLowerCase();
  } catch (_) {
    return false;
  }
  if (isIntranetHost(hostname)) return true;
  return trustedHosts
    .map((h) => String(h || "").trim().toLowerCase())
    .filter(Boolean)
    .includes(hostname);
}

module.exports = { isIntranetHost, shouldAcceptInvalidCertificate };
