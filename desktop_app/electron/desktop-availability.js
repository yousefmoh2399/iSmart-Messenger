function createDesktopAvailability(powerMonitor, onChange) {
  let locked = false;
  let suspended = false;
  let lastAvailable;

  function isAvailable() {
    if (locked || suspended) return false;
    try {
      const state = powerMonitor.getSystemIdleState(300);
      return state !== "locked" && state !== "idle";
    } catch (_) {
      return true;
    }
  }

  function refresh() {
    const available = isAvailable();
    if (available === lastAvailable) return;
    lastAvailable = available;
    onChange();
  }

  powerMonitor.on("lock-screen", () => {
    locked = true;
    refresh();
  });
  powerMonitor.on("unlock-screen", () => {
    locked = false;
    refresh();
  });
  powerMonitor.on("suspend", () => {
    suspended = true;
    refresh();
  });
  powerMonitor.on("resume", () => {
    suspended = false;
    refresh();
  });
  setInterval(refresh, 5000).unref();
  return { isAvailable };
}

module.exports = { createDesktopAvailability };
