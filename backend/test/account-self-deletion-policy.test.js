const assert = require("node:assert/strict");
const test = require("node:test");

const adminSettings = require("../src/admin/app-settings/app-settings.service");
const userService = require("../src/services/user.service");
const controllerPath = require.resolve("../src/controllers/user.controller");

test("the Android deletion policy applies to self-service without disabling iOS", async (t) => {
  const deleted = [];
  let allowAndroidSelfDeletion = false;
  t.mock.method(adminSettings, "getAppSettings", async () => ({
    allowAndroidSelfDeletion,
  }));
  t.mock.method(userService, "deleteUser", async (actor, id) => {
    deleted.push({ actor, id });
    return {};
  });
  t.after(() => delete require.cache[controllerPath]);
  const { deleteMyAccountHandler } = require(controllerPath);

  const request = { user: { id: "member", devicePlatform: "android" }, app: { get: () => null } };
  const response = {
    status(code) {
      assert.equal(code, 200);
      return this;
    },
    json() {},
  };
  let denial;
  await deleteMyAccountHandler(request, response, (error) => { denial = error; });
  assert.equal(denial?.statusCode, 403);
  assert.equal(deleted.length, 0);

  const unexpectedError = (error) => assert.fail(error);
  await deleteMyAccountHandler({
    ...request,
    user: { ...request.user, devicePlatform: "ios" },
  }, response, unexpectedError);
  assert.equal(deleted.length, 1);
  assert.equal(deleted[0].id, request.user.id);

  allowAndroidSelfDeletion = true;
  await deleteMyAccountHandler(request, response, unexpectedError);
  assert.equal(deleted.length, 2);
});
