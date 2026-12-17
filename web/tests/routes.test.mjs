import { test } from "node:test";
import assert from "node:assert/strict";
import { appRoute } from "../src/routes.ts";

test("login, map, notification and consent links are valid destinations", () => {
  for (const hash of ["", "#login", "#signup", "#risk"])
    assert.equal(appRoute(hash).tab, "risk");
  for (const tab of ["parked", "vehicles", "search"])
    assert.equal(appRoute("#" + tab).tab, tab);
  assert.equal(appRoute("#settings").settings, "home");
  assert.equal(appRoute("#settings/tickets").settings, "tickets");
  assert.equal(appRoute("#settings/inbox").settings, "tickets");
  assert.equal(appRoute("#settings/privacy"), undefined);
  assert.equal(appRoute("#settings/report").settings, "report");
  const nonce = "a-_".padEnd(43, "X");
  assert.deepEqual(appRoute("#settings/developer/" + nonce), {
    settings: "developer",
    nonce,
  });
});

test("unknown, partial and overlong routes do not fall back to a valid page", () => {
  for (const hash of [
    "#missing",
    "#vehicles/unknown",
    "#settings/unlisted",
    "#settings/toString",
    "#settings/inbox/unknown",
    "#settings/developer/invalid",
    "#settings/developer/" + "x".repeat(43) + "/extra",
  ])
    assert.equal(appRoute(hash), undefined, hash);
});
