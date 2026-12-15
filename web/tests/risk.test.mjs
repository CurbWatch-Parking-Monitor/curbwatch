import { gunzipSync } from "node:zlib";
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  City, DENVER, BOULDER, SPRINGS, places, nearest,
  MONTGOMERY,
  windowAt,
  parts,
  level,
  locateTicket,
  match,
  durations,
} from "../src/risk.ts";
import { normalizePlate, plateCandidates } from "../src/candidates.js";

test("Boulder and Colorado Springs are searchable without inferring ticket history", () => {
  for (const code of [BOULDER, SPRINGS]) {
    const raw = JSON.parse(gunzipSync(readFileSync("../backend/seeds/" + code.slice(6) + ".json.gz")));
    const city = new City(raw, code);
    assert.equal(city.streetsOnly, true);
    assert.equal(city.data.timeZone, "America/Denver");
    assert.equal(city.citywide, undefined);
    assert.ok(city.blocks.every(b => b.tickets === undefined && b.weekdays === undefined && b.masks.size === 0));
    const first = nearest(places[code].point, city.blocks)[0];
    assert.ok(first.d < 30);
    assert.equal(city.activity(first.b, Date.now(), 2), null);
  }
});

test("Denver has Mountain time, area sweeping and citywide totals only", () => {
  const raw = JSON.parse(gunzipSync(readFileSync("../backend/seeds/denver.json.gz")));
  const city = new City(raw, DENVER);
  assert.equal(raw.timeZone, "America/Denver");
  assert.equal(parts(Date.parse("2026-07-01T05:30:00Z"), raw.timeZone).hour, 23);
  assert.equal(city.citywide.total, Object.values(raw.citywide.categories).reduce((a,b) => a+b));
  assert.equal(city.citywide.top.length, 3);
  const block = city.blocks.find((b) => b.sweeping);
  assert.ok(block);
  assert.equal(block.tickets, undefined);
  assert.equal(city.activity(block, Date.now(), 2), null);
  assert.equal(city.rise(block, Date.now(), Date.now() + 7200000), undefined);
});

test("Bethesda retains weekday totals without an hourly rating", () => {
  const raw = JSON.parse(gunzipSync(readFileSync("../backend/seeds/montgomery-county.json.gz")));
  const nearby = new City(raw, MONTGOMERY);
  const observed = nearby.blocks.filter((b) => b.tickets);
  assert.ok(observed.length);
  for (const b of observed) {
    assert.equal(b.weekdays.length, 7);
    assert.equal(b.weekdays.reduce((a, n) => a + n), b.tickets);
    assert.equal(nearby.activity(b, Date.now(), 2), null);
    assert.equal(nearby.rate(b, 0, 7), null);
  }
});

const data = JSON.parse(
  readFileSync("../ios/CurbWatch/Resources/syracuse-risk.json"),
);
const city = new City(data);
const block = city.streets.get("Marshall St").find((b) => b.block === 100);
const zone = "America/New_York";
test("overlapping viewports keep one copy of each block and preserve the selection", () => {
  const snapshot = (...keys) => ({
    ...data,
    streets: [
      {
        name: "Test St",
        blocks: keys.map((key) => ({ ...block, key, block: 100 })),
      },
    ],
  });
  const near = new City(snapshot("A"));
  const first = near.withViewport([snapshot("A", "B"), snapshot("B", "C")], []);
  assert.equal(first.blocks[0], near.blocks[0]);
  assert.deepEqual(
    first.blocks.map((b) => b.id),
    ["A", "B", "C"],
  );
  const selected = first.blocks[1];
  const next = near.withViewport([snapshot("D")], [selected]);
  assert.equal(next.streets.get("Test St")[1], selected);
  assert.deepEqual(
    next.blocks.map((b) => b.id),
    ["A", "B", "D"],
  );
  assert.equal(near.blocks.length, 1);
});
test(
  "December 9 Syracuse snapshot agrees with native and server for all five durations",
  { skip: data.coverageEnd !== "2026-12-09" },
  () => {
    const at = Date.parse("2026-12-08T15:00Z");
    assert.deepEqual(
      durations.map((h) => city.activity(block, at, h).n),
      [7, 9, 20, 21, 25],
    );
    const result = city.activity(block, at, 4);
    assert.equal(result.percent, 38);
    assert.equal(result.level, 1);
  },
);
test("Dates count once, including high bits, with a shift at the coverage boundary", () => {
  const b = {
    tickets: 5,
    masks: new Map([
      [23, 2n | (1n << 51n)],
      [24, 1n | (1n << 51n)],
    ]),
  };
  const c = new City({
    ...data,
    coverageEnd: "2026-12-07",
    weeks: 52,
    streets: [],
  });
  assert.equal(c.rate(b, 0, 23, 2).n, 2);
  assert.equal(c.rate(b, 0, 2).n, 0);
  assert.equal(c.rate({ ...b, tickets: 0 }, 0, 2), null);
  assert.deepEqual([0.249, 0.25, 0.59, 0.6].map(level), [0, 1, 1, 2]);
});
test("15-minute boundaries, Sunday rollover and daylight saving use city time", () => {
  const at = (m) => windowAt(Date.parse("2026-12-07T04:" + m + "Z"), zone, 1);
  assert.deepEqual(at(14), { day: 6, start: 23, count: 1 });
  for (const m of [15, 45]) assert.equal(at(m).count, 2);
  assert.deepEqual(at(46), { day: 0, start: 0, count: 1 });
  assert.equal(parts(Date.parse("2026-03-08T07:00Z"), zone).hour, 3);
  for (const h of ["05", "06"])
    assert.equal(parts(Date.parse("2026-11-01T" + h + ":30Z"), zone).hour, 1);
});
test("Uncertain locations need a manual choice and ticket pins need an actual intersection", () => {
  assert.ok(match(block.center, 5, city.blocks).confident);
  assert.ok(!match(block.center, 61, city.blocks).confident);
  assert.ok(!match(block.center, 5, [block, block]).confident);
  assert.equal(
    locateTicket(city, "143 Marshall Street").blocks[0].id,
    block.id,
  );
  assert.equal(locateTicket(city, "Marshall Street").pin, null);
  assert.ok(locateTicket(city, "Marshall St & University Ave").pin);
  assert.equal(locateTicket(city, "Unknown place"), undefined);
});
test("Plate candidates ignore state labels, preserve ambiguous letters and remove separators", () => {
  assert.equal(normalizePlate(" ab-0123 "), "AB0123");
  const matches = plateCandidates({
    text: "NEW YORK\nTEST-482\nTEST482",
    confidence: 93,
  });
  assert.equal(matches[0].plate, "TEST482");
  assert.equal(matches[0].lookalikes, true);
  assert.equal(matches.filter((m) => m.plate === "TEST482").length, 1);
});
