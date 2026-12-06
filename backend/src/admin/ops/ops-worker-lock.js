const mongoose = require("mongoose");
const { randomUUID } = require("node:crypto");

const Lock = mongoose.model("OpsWorkerLock", new mongoose.Schema({
  _id: String,
  token: String,
  expiresAt: Date,
}));

async function withWorkerLease(id, action) {
  const now = new Date();
  const token = randomUUID();
  const lock = await Lock.findOneAndUpdate(
    { _id: id, expiresAt: { $lte: now } },
    { $set: { token, expiresAt: new Date(now.getTime() + 3 * 60_000) } },
    { upsert: true, new: true },
  ).lean().catch((error) => {
    // Another worker owns the singleton, or won the concurrent upsert.
    if (error.code === 11000) return null;
    throw error;
  });
  if (!lock) return null;

  const claim = { _id: id, token };
  const pulse = setInterval(() => {
    Lock.updateOne(claim, { $set: { expiresAt: new Date(Date.now() + 3 * 60_000) } }).catch(() => {});
  }, 20_000);
  pulse.unref();
  try {
    return await action(token);
  } finally {
    clearInterval(pulse);
    await Lock.deleteOne(claim).catch(() => {});
  }
}

module.exports = { withWorkerLease };
