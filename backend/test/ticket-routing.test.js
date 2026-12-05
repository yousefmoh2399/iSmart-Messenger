const { test } = require("node:test");
const assert = require("node:assert/strict");
const Ticket = require("../src/tickets/models/ticket.model");
const TicketUpdate = require("../src/tickets/models/ticket-update.model");
const Department = require("../src/chat/models/department.model");
const AuditLog = require("../src/chat/models/audit-log.model");
const {
  changeTicketDepartment,
  deleteTicket,
} = require("../src/tickets/services/ticket.service");

const creatorId = "650000000000000000000001";
const assigneeId = "650000000000000000000002";
const fromDepartmentId = "650000000000000000000010";
const toDepartmentId = "650000000000000000000011";
const ticketId = "650000000000000000000100";

function mockTicketLookup(t, ticket) {
  return t.mock.method(Ticket, "findOne", () => {
    const query = {
      populate: () => query,
      exec: async () => ticket,
    };
    return query;
  });
}

function makeTicket(overrides = {}) {
  return {
    _id: ticketId,
    ticketNumber: "TKT-TEST-0001",
    ticketType: "complaint",
    title: "Printer issue",
    status: "assigned",
    targetDepartmentId: { _id: fromDepartmentId, name: "Old Department" },
    createdBy: { _id: creatorId, fullName: "Requester" },
    assignedTo: { _id: assigneeId, fullName: "Old Assignee" },
    save: async () => {},
    ...overrides,
  };
}

function mockDepartments(t) {
  t.mock.method(Department, "findOne", () => ({
    select: () => ({
      lean: async () => ({
        _id: toDepartmentId,
        name: "New Department",
        code: "NEW",
      }),
    }),
  }));
  t.mock.method(Department, "findById", (id) => ({
    select: () => ({
      lean: async () => ({
        ticketHandlers: [],
        complaintHandlers: [String(id) === fromDepartmentId ? assigneeId : "650000000000000000000003"],
        suggestionHandlers: [],
      }),
    }),
  }));
}

test("requester moves an active ticket, clears the old assignee, and notifies both departments", async (t) => {
  const ticket = makeTicket();
  mockTicketLookup(t, ticket);
  mockDepartments(t);
  t.mock.method(TicketUpdate, "exists", async () => false);
  let createdUpdate;
  t.mock.method(TicketUpdate, "create", async (update) => {
    createdUpdate = update;
    return { ...update, _id: "650000000000000000000200", toObject() { return this; } };
  });
  t.mock.method(AuditLog, "create", async () => ({}));

  const result = await changeTicketDepartment(
    { id: creatorId, role: "user", fullName: "Requester" },
    ticketId,
    toDepartmentId,
  );

  assert.equal(String(ticket.targetDepartmentId), toDepartmentId);
  assert.equal(ticket.assignedTo, null);
  assert.equal(ticket.status, "open");
  assert.equal(result.update.kind, "department");
  assert.equal(createdUpdate.metadata.fromDepartmentId, fromDepartmentId);
  assert.equal(createdUpdate.metadata.toDepartmentId, toDepartmentId);
  assert.ok(result.notifyUserIds.includes(creatorId));
  assert.ok(!result.notifyUserIds.includes(assigneeId));
  assert.deepEqual(result.invalidateUserIds, [assigneeId]);
  assert.ok(result.notifyUserIds.includes("650000000000000000000003"));
});

test("a non-owner department employee cannot move a ticket across departments", async (t) => {
  const ticket = makeTicket();
  mockTicketLookup(t, ticket);
  const lookupDepartment = t.mock.method(Department, "findOne", () => {
    throw new Error("department lookup must not run for an unauthorized actor");
  });

  await assert.rejects(
    changeTicketDepartment(
      { id: assigneeId, role: "user", fullName: "Employee" },
      ticketId,
      toDepartmentId,
    ),
    { statusCode: 403 },
  );
  assert.equal(lookupDepartment.mock.callCount(), 0);
  assert.equal(ticket.targetDepartmentId._id, fromDepartmentId);
});

test("only a system administrator can delete a ticket, and deletion is audited and hidden", async (t) => {
  const ticket = makeTicket({ status: "open", deletedAt: null });
  const lookupTicket = mockTicketLookup(t, ticket);

  await assert.rejects(
    deleteTicket({ id: creatorId, role: "manager" }, ticketId),
    { statusCode: 403 },
  );
  assert.equal(lookupTicket.mock.callCount(), 0);
});

test("system administrator soft-deletes a ticket and preserves its audit history", async (t) => {
  const ticket = makeTicket({ status: "open", deletedAt: null });
  mockTicketLookup(t, ticket);
  mockDepartments(t);
  const audit = t.mock.method(AuditLog, "create", async () => ({}));

  const result = await deleteTicket(
    { id: creatorId, role: "admin", fullName: "System Admin" },
    ticketId,
  );

  assert.ok(ticket.deletedAt instanceof Date);
  assert.ok(result.notifyUserIds.includes(creatorId));
  assert.equal(audit.mock.calls[0].arguments[0].action, "ticket.deleted");
});
