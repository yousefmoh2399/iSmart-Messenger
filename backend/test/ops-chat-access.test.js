const test = require("node:test");
const assert = require("node:assert/strict");
const { assertConversationAccess, serializeConversation } = require("../src/chat/services/chat.service");

const employeeId = "650000000000000000000001";
const serviceId = "650000000000000000000002";
const outsiderId = "650000000000000000000003";
const employee = { id: employeeId, role: "user" };
const service = { _id: serviceId, role: "user", isActive: false };
const direct = {
  _id: "650000000000000000000004",
  type: "direct",
  createdBy: serviceId,
  isActive: true,
  members: [{ _id: employeeId, role: "user", isActive: true },
    { ...service, systemNotificationSource: "backup" }],
};

test("employees can read their own system notices, and the conversation is read-only", async () => {
  for (const role of ["user", "manager", "admin"]) {
    const recipient = { ...employee, role };
    await assertConversationAccess(recipient, direct, null);
    const snapshot = await serializeConversation(direct, recipient.id, null);
    assert.equal(snapshot.canSend, false);
  }
  assert.equal((await serializeConversation(direct, serviceId, null)).canSend, true);
  await assert.rejects(assertConversationAccess({ id: outsiderId, role: "user" }, direct, null),
    { statusCode: 403 });
});

test("the system notice exception does not open direct chats with inactive people", async () => {
  const inactivePersonChat = { ...direct, members: [direct.members[0], service] };
  await assert.rejects(assertConversationAccess(employee, inactivePersonChat, null),
    { statusCode: 403 });
  await assert.rejects(assertConversationAccess(employee, { ...direct, createdBy: employeeId }, null),
    { statusCode: 403 });
});
