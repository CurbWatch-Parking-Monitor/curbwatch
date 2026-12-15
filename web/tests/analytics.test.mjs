import assert from "node:assert/strict";
import test from "node:test";
import { Analytics } from "../src/analytics.ts";
import { validateBatch } from "./events-schema.mjs";

const storage = new Map();
function client(t, send) {
  storage.clear();
  Object.assign(globalThis, {
    window: globalThis,
    document: { hidden: false },
    location: { hash: "" },
    innerWidth: 820,
    matchMedia: () => ({ matches: false }),
    sessionStorage: {
      getItem: (k) => storage.get(k),
      setItem: (k, v) => storage.set(k, v),
      removeItem: (k) => storage.delete(k),
    },
  });
  Object.defineProperty(globalThis, "navigator", {
    configurable: true,
    value: { userAgent: "Mozilla/5.0 (Linux) Chrome/130.0.0.0", onLine: true },
  });
  const events = new Analytics(async (owner, batch) => {
    validateBatch({ events: batch });
    return send(owner, batch);
  });
  t.after(() => events.clear());
  return events;
}

test("only signed-in actions, coarse comparisons and observed reminder responses leave the tab", async (t) => {
  const batches = [];
  const events = client(t, (owner, batch) => batches.push({ owner, batch }));
  events.record("vehicles_opened", { entry: "navigation" });
  assert.equal(storage.size, 0);
  events.account(7);
  events.view("us-ny-syracuse", "private-id-A", 2, "high", "bundled");
  events.view("us-ny-syracuse", "private-id-B", 2, "low", "bundled");
  events.choice("us-ny-syracuse", "private-id-B", 2, "low", "start");
  events.followUp("extend");
  events.reminder("ending", "opened", "local");
  events.followUp("extend");
  events.followUp("depart");
  events.preference("reminders", false);
  events.alert("web_push");
  events.ticket();
  await events.flush();
  assert.equal(batches.length, 1);
  const { owner, batch } = batches[0];
  assert.equal(owner, 7);
  assert.doesNotMatch(JSON.stringify(batch), /private-id|Mozilla/);
  assert.deepEqual(
    batch.map((e) => e.event_name),
    [
      "session_started",
      "activity_viewed",
      "activity_viewed",
      "parking_choice",
      "reminder_observed",
      "reminder_follow_up",
      "preference_changed",
      "alert_opened",
      "ticket_opened",
    ],
  );
  assert.deepEqual(batch[3].event_data, {
    action: "start",
    level: "low",
    comparison: "high_to_lower",
    alternatives: "one",
  });
  assert.equal(batch.at(-1).event_data.since_alert, "under_5m");
});

test("offline queue keeps IDs across indexed rejections and is cleared on loss of authorization", async (t) => {
  const batches = [];
  const events = client(t, (owner, batch) => {
    batches.push(batch);
    if (batches.length === 1) throw { status: 400, error: { index: 1 } };
    throw { status: 403 };
  });
  navigator.onLine = false;
  events.account(9);
  events.record("duration_selected", { hours: 2 });
  events.record("pwa_installed");
  await events.flush();
  assert.equal(batches.length, 0);
  navigator.onLine = true;
  await events.flush();
  await events.flush();
  assert.deepEqual(batches[1], [batches[0][0], batches[0][2]]);
  assert.equal(storage.size, 0);
  events.record("pwa_installed");
  await events.flush();
  assert.equal(batches.length, 2);
});

test("a late failure from the previous account cannot drop the new session", async (t) => {
  let finish;
  const batches = [];
  const events = client(t, (owner, batch) => {
    batches.push(batch);
    if (owner === 1)
      return new Promise((resolve, reject) => {
        finish = () => reject({ status: 401 });
      });
  });
  events.account(1);
  const pending = events.flush();
  events.account(2);
  finish();
  await pending;
  await events.flush();
  assert.equal(batches[1].length, 1);
  assert.notEqual(batches[1][0].session_id, batches[0][0].session_id);
  assert.equal(storage.has("cw-events-v1-1"), false);
});

test("foreground time, retries and session identifiers respect visibility", async (t) => {
  const sent = [];
  const events = client(t, (_, batch) => sent.push(...batch));
  events.account(4);
  document.hidden = true;
  events.background();
  assert.equal(sent.length, 0, "page teardown must not start a fetch");
  assert.equal(
    JSON.parse(storage.get("cw-events-v1-4")).at(-1).event_name,
    "session_ended",
  );
  navigator.onLine = false;
  events.record("pwa_installed");
  document.hidden = false;
  events.foreground();
  navigator.onLine = true;
  await events.flush();
  assert.deepEqual(
    sent.map((e) => e.event_name),
    ["session_started", "session_ended", "session_started"],
  );
  assert.notEqual(sent[0].session_id, sent[2].session_id);
  assert.deepEqual(
    sent.map((e) => e.sequence),
    [1, 2, 1],
  );
});
