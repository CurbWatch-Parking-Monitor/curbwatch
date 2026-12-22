import { chromium, webkit } from "playwright";
import { fromGeojsonVt } from "@maplibre/vt-pbf";
import { tileOrigin } from "../src/basemap.ts";
import { mapPadding } from "../src/region.ts";
import { createHash } from "node:crypto";
import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { extname } from "node:path";
import { gunzipSync } from "node:zlib";
import assert from "node:assert/strict";
import { DENVER, BOULDER, SPRINGS, BUFFALO, DC, MONTGOMERY, NYC, places, SYR } from "../src/risk.ts";
import { validateBatch } from "./events-schema.mjs";
const observed = new Set();
let historyReads = 0;
let testingCounty = false;
let testingEnrollment = false;
let fortCollinsSearches = 0;
let repeatPage = true;
const database = { profile: {}, cars: [], current: null };
const history = new Map();
async function read(req) {
  let body = "";
  for await (const chunk of req) body += chunk;
  return JSON.parse(body);
}
const HYATTSVILLE = "us-md-hyattsville";
places[HYATTSVILLE] = { name: "Hyattsville, MD", point: [-76.94, 38.955] };
const areaRequests = [];
let cityCodes = [SYR];
let enrollments = 0;
const email = "driver-" + Date.now() + "@example.invalid";
const password = "Testing-9072-Fake!";
const driver = { id: 1, email, first_name: "Test", last_name: "Driver" };
const fixture = {
  tickets: [
    {
      ticket_number: "0001",
      description: "Sample ticket",
      location_name: "100 Block Marshall St",
      issued_at: "2026-11-20T17:00:00Z",
      balance_cents: 4000,
      fine_cents: 3500,
      surcharge_cents: 500,
      status_id: 13,
      status: "Status 13",
    },
    {
      ticket_number: "0002",
      description: "Parking violation",
      issued_at: "2026-03-02T16:18:00Z",
      balance_cents: 0,
      fine_cents: 4000,
      status_id: 19,
      status: "Paid in full",
    },
    {
      ticket_number: "0003",
      description: "Parking violation",
      issued_at: "2026-02-03T15:17:00Z",
      balance_cents: 0,
      fine_cents: 4000,
      status_id: 12,
      status: "Adjudication dismissed",
    },
    {
      ticket_number: "0004",
      description: "Parking violation",
      issued_at: "2026-01-30T14:53:00Z",
      balance_cents: 0,
      fine_cents: 4000,
      status_id: 16,
      status: "Adjudication sustained",
    },
  ],
};
const registration = {
  id: "00000000-0000-4000-8000-000000000123",
  city: SYR,
  last_success: "2026-12-08T14:00:00Z",
  plate: "TEST482",
  state: "NY",
  license_type: "",
  notifications_enabled: false,
  failures: 0,
};
let rejectChange = false;
let enrollmentFailure;
const subscriptions = [];

// Requests from a service-worker-controlled WebKit page can bypass page.route.
// Return the same records and failures from the HTTP server and Playwright.
function garageResponse(path, method, data) {
  if (path === "/api/v1/web/vehicles/") {
    assert.equal(method, "GET");
    return { json: { results: subscriptions, next: null } };
  }
  if (path === "/api/v1/web/tickets/") {
    assert.equal(method, "GET");
    historyReads++;
    const results = fixture.tickets.map(details => ({
      vehicle: registration.id, number: details.ticket_number, details,
    }));
    return { json: { results, count: results.length, next: null } };
  }
  if (path === "/api/v1/web/vehicles/" + registration.id + "/") {
    assert.equal(method, "PATCH");
    assert.deepEqual(data, {
      notifications_enabled: !registration.notifications_enabled,
    });
    if (rejectChange) return { status: 503, json: {} };
    registration.notifications_enabled = data.notifications_enabled;
    return { json: data };
  }
  if (path === "/api/v1/web/garage-cars/" + database.cars[0]?.id + "/") {
    assert.equal(method, "PUT");
    assert.equal(data.revision, database.cars[0].revision);
    database.cars[0] = { ...data, revision: data.revision + 1 };
    return { json: database.cars[0] };
  }
  assert.equal(method, "POST");
  if (path === "/api/v1/web/vehicles/garage/") {
    const { car, importing, ...fields } = data;
    assert.equal(importing, false);
    if (data.plate === "TEST482") {
      assert.deepEqual(fields, {
        plate: "TEST482",
        state: "NY",
        license_type: "PAS",
        notifications_enabled: false,
        confirmed: true,
      });
      assert.deepEqual(car.tickets, []);
      if (enrollmentFailure) {
        const response = enrollmentFailure;
        enrollmentFailure = undefined;
        return response;
      }
    } else {
      assert.deepEqual(fields, {
        plate: "NEW731",
        state: "PA",
        license_type: "COM",
        notifications_enabled: true,
        confirmed: true,
      });
      enrollments++;
      if (enrollments === 1) {
        return { status: 503, json: { detail: "Retry enrollment" } };
      }
    }
    const saved = data.plate === "TEST482"
      ? registration
      : { ...fields, id: crypto.randomUUID(), city: SYR };
    database.cars.push({ ...car, id: crypto.randomUUID(), revision: 1 });
    subscriptions.push(saved);
    return { json: [saved] };
  }
  assert.fail("Unexpected API path " + path);
}
const { streets, ...header } = JSON.parse(await readFile("../ios/CurbWatch/Resources/syracuse-risk.json"));
const files = new Map();
function release(code) {
  const [x,y]=places[code].point;
  const rows=code===SYR?streets:[{name:"Offline Avenue",blocks:[{key:code+"-one",block:100,from:"A",to:"B",lines:[[x-.001,y,x+.001,y]]}]}];
  const raw=JSON.stringify(rows);
  const hash=createHash("sha256").update(raw).digest("hex");
  files.set(hash,raw);
  return {code,revision:"fixture",header:code===SYR?header:{...header,city:places[code].name,version:4,weeks:0,categories:[]},files:[{hash,length:Buffer.byteLength(raw),size:Buffer.byteLength(raw),bounds:[x-1,y-1,x+1,y+1],streets:rows.map(r=>r.name)}]};
}
const context = {};
for(const name of ["region","bethesda-context","syracuse-context"]){
  const bytes=await readFile("../backend/map_context/"+name+".json");
  context[name]={hash:createHash("sha256").update(bytes).digest("hex"),size:bytes.length};
}
const catalog={version:1,cities:Object.keys(places).map(release),context};
const server = createServer(async (req, res) => {
  const path = new URL(req.url, "http://localhost").pathname;
  if (path === "/web-config.json") {
    res.setHeader("Content-Type", "application/json");
    return res.end("{}");
  }
  const signedIn = req.headers.cookie?.includes("test-driver=1");
  if(path.startsWith("/api/v1/web/maps/")){
    if(!signedIn){res.writeHead(401);return res.end()}
    res.setHeader("Content-Type","application/json");
    if(path.endsWith("/catalog/"))return res.end(JSON.stringify({...catalog,cities:catalog.cities.filter(c=>cityCodes.includes(c.code))}));
    const id=path.split("/").at(-2);
    if(files.has(id))return res.end(files.get(id));
    if(["bethesda-context","syracuse-context","region"].includes(id))return res.end(await readFile("../backend/map_context/"+id+".json"));
    res.writeHead(404);return res.end()
  }
  if (path === "/api/v1/web/legal/") {
    res.setHeader("Content-Type", "application/json");
    return res.end(JSON.stringify({
      privacy: [
        { kind: "h2", text: "Vehicles and tickets" },
        { kind: "p", text: "Your monitoring history stays in your account." },
        { kind: "li", text: "Contact hello@curbwatch.io for help." },
      ],
      terms: [{ kind: "h2", text: "Ticket checks and vehicle monitoring" }],
    }));
  }
  if(path.startsWith("/api/v1/web/maps/")){
    if(!signedIn){res.writeHead(401);return res.end()}
    res.setHeader("Content-Type","application/json");
    if(path.endsWith("/catalog/"))return res.end(JSON.stringify(catalog));
    const id=path.split("/").at(-2);
    if(files.has(id))return res.end(files.get(id));
    if(["bethesda-context","syracuse-context","region"].includes(id))return res.end(await readFile("../backend/map_context/"+id+".json"));
    res.writeHead(404);return res.end()
  }
  if (path === "/api/v1/web/bootstrap/") {
    res.setHeader("Content-Type", "application/json");
    return res.end(
      JSON.stringify({
        user: signedIn ? driver : null,
        map_key: signedIn ? "01".repeat(32) : "",
        expires_at: signedIn ? "2099-01-01T00:00:00Z" : null,
        push_key: "",
        ticket_push: false,
      }),
    );
  }
  if (path.startsWith("/api/v1/web/auth/")) {
    let body = "";
    for await (const chunk of req) body += chunk;
    const data = JSON.parse(body);
    res.setHeader("Content-Type", "application/json");
    if (path.endsWith("/logout/")) {
      res.setHeader("Set-Cookie", "test-driver=; Max-Age=0; Path=/");
      res.writeHead(204);
      return res.end();
    }
    if (data.email !== email || data.password !== password) {
      res.writeHead(401);
      return res.end(JSON.stringify({ detail: "Invalid email or password." }));
    }
    if (path.endsWith("/signup/")) {
      assert.equal(data.first_name, driver.first_name);
      assert.equal(data.last_name, driver.last_name);
    } else assert.equal(path, "/api/v1/web/auth/login/");
    res.setHeader("Set-Cookie", "test-driver=1; Path=/; HttpOnly");
    return res.end(JSON.stringify({ user: driver }));
  }
  if (path.startsWith("/api/v1/web/")) {
    if (!signedIn) {
      res.writeHead(401);
      return res.end();
    }
    assert.equal(req.headers["x-curbwatch-owner"], String(driver.id));
    res.setHeader("Content-Type", "application/json");
    if (path === "/api/v1/web/account-data/") {
      if (req.method === "PUT") {
        Object.assign(database.profile, await read(req));
        return res.end(JSON.stringify(database.profile));
      }
      return res.end(JSON.stringify(database));
    }
    if (path === "/api/v1/web/parking/") {
      if (req.method === "POST") {
        const stay = await read(req);
        assert.equal(stay.owner, driver.id);
        assert.equal(stay.consent, true);
        history.set(stay.client_id, stay);
        database.current = stay.current ? stay : null;
        return res.end(JSON.stringify(stay));
      }
      return res.end(
        JSON.stringify({ results: [...history.values()], next: null }),
      );
    }
    if (path === "/api/v1/web/analytics/events/") {
      assert.equal(req.method, "POST");
      let body = "";
      for await (const chunk of req) body += chunk;
      const batch = JSON.parse(body);
      validateBatch(batch);
      for (const event of batch.events) observed.add(event.event_name);
      return res.end(JSON.stringify({accepted: batch.events.length, duplicates: 0}));
    }
    if (path === "/api/v1/web/profile/api-key/") {
      let key;
      if (req.method === "POST") {
        const { action, scopes, vehicles } = await read(req);
        assert.equal(action, "create");
        assert.deepEqual(vehicles, ["ny-syr", "ny-nyc"]);
        key = { prefix: "cw_test", created: "2026-12-01T00:00:00Z", scopes, vehicles };
      }
      return res.end(
        JSON.stringify({
          usage: {
            plan: "Free",
            reads: { remaining: 100, limit: 100 },
            checks: { remaining: 5, limit: 5 },
            requests_per_second: 1,
            reset_at: "2027-01-01T00:00:00Z",
          },
          key,
          scopes: ["activity:read", "vehicles:read", "tickets:read", "checks:run"],
          docs: "/docs/",
          mcp: "https://api.example.invalid/mcp",
          vehicles: [
            { id: "ny-syr", state: "NY", plate: "ABC123", city_id: SYR },
            { id: "pa-syr", state: "PA", plate: "ABC123", city_id: SYR },
            { id: "ny-nyc", state: "NY", plate: "ABC123", city_id: NYC },
            { id: "pa-nyc", state: "PA", plate: "ABC123", city_id: NYC },
          ],
          agents: [],
          hooks: [],
        }),
      );
    }
    if (path === "/api/v1/web/streets/overview/") {
      assert.equal(req.method, "POST");
      let body = "";
      for await (const chunk of req) body += chunk;
      const { west, east, code } = JSON.parse(body);
      const meters = (lon) => Math.round((lon * Math.PI * 6378137) / 180);
      // One high-activity line across the requested part of Midtown.
      const high =
        code === NYC
          ? `M${meters(west)} -4976124L${meters(east)} -4976124`
          : "";
      return res.end(
        JSON.stringify({
          unrated: "",
          low: "",
          moderate: "",
          high,
          weekday: "",
        }),
      );
    }
    const viewport = path === "/api/v1/web/streets/viewport/";
    if (viewport || path === "/api/v1/web/streets/nearby/") {
      assert.equal(req.method, "POST");
      let body = "";
      for await (const chunk of req) body += chunk;
      const request = JSON.parse(body);
      const code = viewport
        ? request.code
        : [DC, DENVER, BOULDER, SPRINGS, MONTGOMERY, NYC, BUFFALO, HYATTSVILLE].find(
            (id) =>
              places[id].point[0] === request.longitude &&
              places[id].point[1] === request.latitude,
          );
      assert.ok([DC, DENVER, BOULDER, SPRINGS, MONTGOMERY, NYC, BUFFALO, HYATTSVILLE].includes(code));
      const [x, y] = places[code].point;
      if (!viewport) areaRequests.push([x, y]);
      if ([DENVER, BOULDER, SPRINGS, HYATTSVILLE].includes(code)) {
        // Draw actual downtown geometry and variable-length coverage in the PWA.
        const seed = code === HYATTSVILLE ? code : code.slice(6);
        const data = JSON.parse(gunzipSync(await readFile(`../backend/seeds/${seed}.json.gz`)));
        const snapshot = code === HYATTSVILLE
          ? { ...release(code).header, streets: data }
          : data;
        for (const street of snapshot.streets) {
          street.blocks = street.blocks.filter(({ lines }) =>
            lines.some(
              ([lon, lat]) => Math.abs(lon - x) < 0.01 && Math.abs(lat - y) < 0.008,
            ),
          );
          for (const block of street.blocks) block.key = String(block.segment);
        }
        snapshot.streets = snapshot.streets.filter((s) => s.blocks.length);
        return res.end(
          JSON.stringify({ code, revision: "test-revision", truncated: false, snapshot }),
        );
      }
      if (code === MONTGOMERY) {
        const snapshot = JSON.parse(
          gunzipSync(await readFile("../backend/seeds/montgomery-county.json.gz")),
        );
        return res.end(JSON.stringify({ code, revision: "test-revision", truncated: false, snapshot }));
      }
      const block = {
        key: "center",
        block: 100,
        from: "First",
        to: "Second",
        tickets: 1,
        lines: [[x - 0.001, y, x + 0.001, y]],
      };
      // More than 200 closer blocks used to hide activity at both edges.
      const blocks = [block];
      if (viewport) {
        for (const side of [-1, 1]) {
          const lon = x + side * 0.035;
          if (lon < request.west || lon > request.east) continue;
          blocks.push({
            ...block,
            key: "edge" + side,
            block: 200 + side,
            lines: [[lon, y - 0.002, lon, y + 0.002]],
          });
        }
        for (let i = 0; i < 210; i++) {
          const lat = y + 0.001 + i / 50000;
          blocks.push({
            ...block,
            key: "inner" + i,
            block: 300 + i,
            lines: [[x - 0.001, lat, x + 0.001, lat]],
          });
        }
      }
      return res.end(
        JSON.stringify({
          code,
          revision: "test-revision",
          truncated: false,
          snapshot: {
            city: places[code].name,
            timeZone: "America/New_York",
            weeks: 52,
            coverageEnd: "2026-12-09",
            attribution: "Test data",
            categories: [],
            streets: [{
              name: code === DC ? "10th St NW" : code === BUFFALO ? "Main St" : "W 40 St",
              blocks,
            }],
          },
        }),
      );
    }
    if (path === "/api/v1/web/cities/")
      return res.end(
        JSON.stringify({ results: [
          ...cityCodes.map((code) => ({ code, ticket_checks: !code.startsWith("us-co-") })),
          { code: "us-ny-example", name: "Example, NY", ticket_checks: true },
          ...[
            ["us-md-frederick", "Frederick", "frederickmd"],
            ["us-md-prince-georges-county", "Prince George’s County", "princegeorgescountymd"],
          ].map(([code, name, tenant]) => ({
            code, name: name + ", MD", ticket_checks: true,
            summary: { ticket_only: true, provider: "Passport", portal: "https://" + tenant + ".rmcpay.com/" },
          })),
        ] }),
      );
    if (path === "/api/v1/web/vehicles/garage/" && !database.cars.length && testingEnrollment) {
      assert.equal(req.method, "POST");
      assert.deepEqual(await read(req), {
        plate: "CHECK1", state: "NY", license_type: "PAS", confirmed: true,
      });
      for (const city of [SYR, DC])
        subscriptions.push({ ...registration, id: crypto.randomUUID(), plate: "CHECK1", city });
      return res.end(JSON.stringify(subscriptions));
    }
    if (testingEnrollment && path.endsWith("/fort-collins/")) {
      assert.equal(req.method, "POST");
      assert.ok(subscriptions.some(v => path === "/api/v1/web/vehicles/" + v.id + "/fort-collins/"));
      assert.deepEqual(await read(req), { plate: "CHECK1", state: "NY", confirmed: true });
      fortCollinsSearches++;
      if (fortCollinsSearches === 3) {
        res.writeHead(503, { "Content-Type": "application/json" });
        return res.end(JSON.stringify({ detail: "Fort Collins search unavailable." }));
      }
      const result = fortCollinsSearches === 1 ? "no_vehicle_match" : "review_required";
      return res.end(JSON.stringify({ result }));
    }
    if (testingEnrollment && req.method === "DELETE") {
      assert.equal(path, "/api/v1/web/vehicles/garage/" + subscriptions[0].id + "/");
      subscriptions.length = 0;
      res.writeHead(204);
      return res.end();
    }
    if (testingCounty && path === "/api/v1/web/vehicles/") {
      const vehicle = { ...registration, plate: "DEMO123", state: "VA", city: MONTGOMERY };
      return res.end(JSON.stringify({ results: [vehicle], count: 1, next: null }));
    }
    if (testingCounty && path === "/api/v1/web/tickets/") {
      const p = Number(new URL(req.url, "http://localhost").searchParams.get("page"));
      const results = Array.from({ length: p === 1 ? 50 : 1 }, (_, i) => ({
        vehicle: registration.id, number: String(100000001 + i + 50 * (p - 1)),
        details: { description: "Example meter ticket", status: "Unknown", balance_cents: 100, issued_on: "2026-06-01" },
      }));
      if (p === 2 && repeatPage) {
        results[0].number = "100000001";
        repeatPage = false;
      }
      return res.end(JSON.stringify({ count: 51, results, next: p === 1 ? "next" : null }));
    }
    const response = garageResponse(
      path, req.method, req.method === "GET" ? null : await read(req),
    );
    res.writeHead(response.status ?? 200, response.headers ?? {});
    return res.end(JSON.stringify(response.json));
  }
  try {
    const bytes = await readFile(
      "dist/browser" + (path === "/" ? "/index.html" : path),
    );
    res.setHeader(
      "Content-Type",
      {
        ".html": "text/html",
        ".js": "text/javascript",
        ".mjs": "text/javascript",
        ".json": "application/json",
        ".webmanifest": "application/manifest+json",
        ".css": "text/css",
        ".png": "image/png",
        ".svg": "image/svg+xml",
        ".woff2": "font/woff2",
      }[extname(path === "/" ? "index.html" : path)] ||
        "application/octet-stream",
    );
    res.end(bytes);
  } catch {
    res.writeHead(404);
    res.end();
  }
});

// Exercise MapLibre's vector decoder and rendering without using a live
// map service or sharing fixture locations from the browser tests.
const tile = Buffer.from(fromGeojsonVt({
  transportation: {
    features: [{ type: 2, geometry: [[[0, 2048], [4096, 2048]]], tags: { class: "minor" } }],
  },
}, { version: 2, extent: 4096 }));
const headers = { "access-control-allow-origin": "*" };
// MapLibre workers can bypass Playwright's WebKit routing. Serve fixture
// tiles on a second loopback port so they stay cross-origin and local.
let localTiles = 0;
const tileServer = createServer((req, res) => {
  assert.match(req.url, /^\/fixture\/\d+\/\d+\/\d+\.pbf$/);
  for (const name of ["cookie", "referer", "authorization"])
    assert.equal(req.headers[name], undefined);
  localTiles++;
  res.writeHead(200, { ...headers, "Content-Type": "application/x-protobuf" });
  res.end(tile);
});

async function mockTiles(ctx) {
  const origin = process.env.PWA_URL ? tileOrigin : "http://127.0.0.1:" + tileServer.address().port;
  const start = localTiles;
  let tiles = 0;
  await ctx.route(tileOrigin + "/**", async (route) => {
    const request = route.request();
    const sent = await request.allHeaders();
    for (const name of ["cookie", "referer", "authorization"])
      assert.equal(sent[name], undefined);
    const { pathname, search } = new URL(request.url());
    assert.equal(search, "");
    if (pathname === "/planet")
      return route.fulfill({
        headers,
        json: { tiles: [origin + "/fixture/{z}/{x}/{y}.pbf"], maxzoom: 14 },
      });
    assert.match(pathname, /^\/fixture\/\d+\/\d+\/\d+\.pbf$/);
    tiles++;
    return route.fulfill({ headers, body: tile, contentType: "application/x-protobuf" });
  });
  return () => tiles + localTiles - start;
}

async function checkIntegrationPlates(browser, url) {
  const ctx = await browser.newContext({
    serviceWorkers: "block",
    viewport: { width: 390, height: 844 },
  });
  await ctx.addCookies([{ url, name: "test-driver", value: "1" }]);
  const page = await ctx.newPage();
  await mockTiles(ctx);
  const nonce = "test-agent".padEnd(43, "x");
  const scopes = ["tickets:read", "checks:run"];
  const submissions = [];
  const hooks = [];
  await page.route("**/web/profile/api-key/**", async (route) => {
    const request = route.request();
    const response = await route.fetch({ method: "GET" });
    const data = await response.json();
    // The key has only one of the two PA city enrollments.
    data.key = { id: "key", scopes, vehicles: ["ny-syr", "ny-nyc", "pa-syr"] };
    data.usage.webhook_destinations = 2;
    data.events = ["ticket.created"];
    data.agents = [{ id: "existing", label: "Existing agent", scopes, vehicles: ["ny-syr", "ny-nyc"] }];
    data.hooks = hooks;
    if (request.url().endsWith("?consent=" + nonce))
      data.consent = { label: "Test agent", host: "example.invalid", scopes };
    if (request.method() === "POST") {
      const body = request.postDataJSON();
      submissions.push(body);
      if (body.action === "subscribe")
        hooks.push({ ...body, id: "hook", history: [] });
    }
    await route.fulfill({ json: data });
  });
  await page.goto(url + "/#settings/developer/" + nonce);
  const form = page.locator("cw-developer");
  const agent = form.locator("section").filter({ hasText: "Connect Test agent?" });
  const hooksPanel = form.locator("details").filter({ hasText: "Webhooks" });
  const ny = (panel) => panel.getByLabel("NY ABC123", { exact: true });
  const pa = (panel) => panel.getByLabel("PA ABC123", { exact: true });
  await ny(agent).waitFor();
  await form.getByText("Connected MCP agents (1)").click();
  await form.locator("article").getByText("NY ABC123", { exact: true }).waitFor();
  await hooksPanel.locator("summary").click();
  for (const panel of [agent, hooksPanel]) {
    assert.equal(await panel.getByRole("checkbox", { name: /ABC123/ }).count(), 2);
    assert.ok(await ny(panel).isChecked());
    assert.ok(await pa(panel).isChecked());
  }
  assert.ok(!(await agent.getByLabel("Run fresh checks").isChecked()));
  await ny(agent).uncheck();
  assert.ok(await ny(hooksPanel).isChecked());
  await pa(hooksPanel).uncheck();
  await hooksPanel.getByLabel("HTTPS destination").fill("https://example.invalid/events");
  await hooksPanel.getByLabel("ticket.created").check();
  await hooksPanel.getByRole("button", { name: "Add destination" }).click();
  await hooksPanel.locator("article").getByText("NY ABC123", { exact: true }).waitFor();
  assert.deepEqual(submissions[0].vehicles, ["ny-syr", "ny-nyc"]);
  assert.ok(await pa(hooksPanel).isChecked());
  await ny(agent).waitFor();
  assert.ok(!(await ny(agent).isChecked()));
  const connected = page.waitForResponse((r) =>
    r.request().method() === "POST" && r.url().endsWith("/profile/api-key/"),
  );
  await agent.getByRole("button", { name: "Allow" }).click();
  await connected;
  assert.equal(submissions[1].action, "connect");
  assert.deepEqual(submissions[1].vehicles, ["pa-syr"]);
  assert.deepEqual(submissions[1].scopes, ["tickets:read"]);
  await ctx.close();
}

async function checkSplash(browser, url) {
  const ctx = await browser.newContext({ serviceWorkers: "block" });
  await ctx.addCookies([{ url, name: "test-driver", value: "1" }]);
  const page = await ctx.newPage();
  const account = Promise.withResolvers();
  const catalog = Promise.withResolvers();
  await page.route("**/web/bootstrap/", async (route) => {
    await account.promise;
    await route.continue();
  });
  await page.route("**/maps/catalog/", async (route) => {
    await catalog.promise;
    await route.fulfill({ json: { cities: [] } });
  });
  await page.goto(url);
  const splash = page.getByRole("status", { name: "Loading CurbWatch" });
  await splash.locator("svg").waitFor();
  assert.equal((await page.locator("body").innerText()).trim(), "");
  const delayed = splash.getByText("CurbWatch is taking a little longer to load.");
  await delayed.waitFor();

  // Restoring the account should not restart the splash or its delay.
  account.resolve();
  await page.locator("cw-parking").waitFor({ state: "attached" });
  assert.ok(await delayed.isVisible());
  catalog.resolve();
  await page.getByRole("link", { name: "Retry" }).waitFor();
  assert.ok(await splash.isHidden());
  await ctx.close();
}

async function checkMonitoring(browser, url) {
  // Intercept all telemetry in a fresh context, independently of the PWA cache.
  const ctx = await browser.newContext({ serviceWorkers: "block" });
  const page = await ctx.newPage();
  await mockTiles(ctx);
  const ingest = "https://ingest.example.invalid";
  await ctx.addCookies([{ url, name: "session", value: "PRIVATE_COOKIE" }]);
  await ctx.route(url + "/web-config.json", async (route) => {
    const headers = await route.request().allHeaders();
    assert.equal(headers.cookie, undefined);
    assert.equal(headers.referer, undefined);
    await route.fulfill({
      json: {
        dsn: "https://client@ingest.example.invalid/42",
        environment: "development",
        release: "curbwatch-web@test",
      },
    });
  });
  const reports = [];
  await ctx.route(ingest + "/**", (route) => {
    const request = route.request();
    const feedback = request.postData()?.includes('"type":"feedback"');
    if (feedback) reports.push(request);
    return route.fulfill({
      status: feedback && reports.length === 1 ? 503 : 200,
      headers: { "Access-Control-Allow-Origin": "*" },
      json: {},
    });
  });
  await page.goto(url + "/#settings/report");
  await page.getByRole("heading", { name: "Log in" }).waitFor();
  assert.equal(await page.locator("cw-bug-report").count(), 0);
  await ctx.addCookies([{ url, name: "test-driver", value: "1" }]);
  await page.goto(url + "/?code=PRIVATE_QUERY#risk");
  const dialog = page.getByRole("dialog");
  await page.getByRole("button", { name: "Profile and settings" }).click();
  await dialog.getByRole("button", { name: "Report a bug" }).click();
  const description = dialog.getByLabel("What happened?");
  const submit = dialog.getByRole("button", { name: "Send report" });
  await submit.waitFor();
  assert.ok(await submit.isDisabled());
  await description.fill("PRIVATE_DRAFT");
  await dialog.getByRole("button", { name: "Back to settings" }).click();
  await dialog.getByRole("button", { name: "Close settings" }).click();
  await dialog.waitFor({ state: "hidden" });
  await page.getByRole("button", { name: "Report a bug" }).click();
  assert.equal(await description.inputValue(), "");
  // A report must never include private query or fragment parameters.
  const nonce = "PRIVATE_ROUTE".padEnd(43, "x");
  await page.evaluate((nonce) => {
    history.replaceState(null, "", "/?code=PRIVATE_TOKEN#settings/developer/" + nonce);
  }, nonce);
  await description.fill("   ");
  assert.ok(await submit.isDisabled());
  await description.fill("🅿".repeat(4096));
  assert.ok(await submit.isEnabled());
  await description.fill("a".repeat(4097));
  await dialog.getByText(/too long/).waitFor();
  assert.ok(await submit.isDisabled());
  const message = "Street search stopped responding.";
  await description.fill(message);
  assert.equal(reports.length, 0);
  await submit.click();
  await dialog.getByText(/Couldn’t send your report/).waitFor();
  assert.equal(await description.inputValue(), message);
  await submit.click();
  await dialog.getByText(/Report sent/).waitFor();
  assert.equal(reports.length, 2);
  for (const report of reports) {
    const headers = await report.allHeaders();
    assert.equal(headers.cookie, undefined);
    assert.equal(headers.referer, undefined);
    const body = report.postData();
    assert.doesNotMatch(body, /PRIVATE_|#settings|#risk/);
    const [, item, event] = body.trim().split("\n").map(JSON.parse);
    assert.equal(item.type, "feedback");
    assert.deepEqual(event.contexts.feedback, {
      message,
      name: "Test Driver",
      contact_email: email,
      source: "api",
    });
    assert.deepEqual(event.user, { ...driver, id: "1", name: "Test Driver" });
    assert.equal(event.request, undefined);
    assert.equal(event.breadcrumbs, undefined);
  }
  // Automatic errors must still be anonymous after a signed-in report.
  const envelope = page.waitForRequest(
    (req) =>
      req.method() === "POST" &&
      req.url().startsWith(ingest + "/api/42/envelope/"),
    { timeout: 10000 },
  );
  await page.evaluate(() => {
    const error = new TypeError("PRIVATE_PLATE 43.049,-76.123");
    error.stack =
      "TypeError: PRIVATE_PLATE\n    at PRIVATE_NAME (" +
      location.origin +
      "/main-ABCD.js?PRIVATE_QUERY:19:6)";
    window.dispatchEvent(new ErrorEvent("error", { error }));
  });
  const request = await envelope;
  const headers = await request.allHeaders();
  assert.equal(headers.cookie, undefined);
  assert.equal(headers.referer, undefined);
  const body = request.postData();
  assert.doesNotMatch(body, /PRIVATE_|43\.049/);
  assert.ok(!body.includes(email));
  const [, item, event] = body.trim().split("\n").map(JSON.parse);
  assert.equal(item.type, "event");
  assert.equal(event.environment, "development");
  assert.equal(event.release, "curbwatch-web@test");
  assert.equal(event.user, undefined);
  assert.equal(event.request, undefined);
  assert.equal(event.breadcrumbs, undefined);
  const [exception] = event.exception.values;
  assert.equal(exception.type, "TypeError");
  assert.equal(exception.stacktrace.frames[0].filename, "/main-ABCD.js");
  assert.equal(exception.stacktrace.frames[0].lineno, 19);
  await dialog.getByRole("button", { name: "Done" }).click();
  await dialog.waitFor({ state: "hidden" });
  await ctx.close();
}

const browser = await (process.env.WEBKIT
  ? webkit.launch()
  : chromium.launch({ executablePath: process.env.CHROMIUM_PATH }));
try {
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  await new Promise((r) => tileServer.listen(0, "127.0.0.1", r));
  const url =
    process.env.PWA_URL || "http://127.0.0.1:" + server.address().port;
  assert.ok(
    ["localhost", "127.0.0.1"].includes(new URL(url).hostname),
    "Only use a disposable local test server",
  );
  if (!process.env.PWA_URL) {
    await checkSplash(browser, url);
    await checkMonitoring(browser, url);
    await checkIntegrationPlates(browser, url);
  }
  const ctx = await browser.newContext({
    timezoneId: "America/New_York",
    permissions: ["geolocation"],
    geolocation: { latitude: 43.0416, longitude: -76.13555, accuracy: 4 },
  });
  const page = await ctx.newPage();
  const tileCount = await mockTiles(ctx);
  // In vector mode the activity canvas must let the WebGL map show through.
  const checkBase = (vector) =>
    page.waitForFunction((vector) => {
      const canvas = document.querySelector("cw-map>canvas");
      if (!canvas || !canvas.width) return false;
      const alpha = canvas.getContext("2d").getImageData(0, 0, 1, 1).data[3];
      return vector ? alpha === 0 : alpha === 255;
    }, vector);
  const errors = [];
  page.on("pageerror", (e) => {
    console.error(e);
    errors.push(e.message);
  });
  page.on("console", (m) => {
    if (m.type() === "error" && !m.text().includes("ERR_INTERNET_DISCONNECTED"))
      console.log(m.text().slice(0, 300));
  });
  page.setDefaultTimeout(10000);
  const shot = async (name) => {
    if (process.env.CW_SHOTS)
      await page.locator("main").evaluate(async (e) => {
        await new Promise(requestAnimationFrame);
        await new Promise(requestAnimationFrame);
        await Promise.allSettled(
          e
            .getAnimations({ subtree: true })
            .filter((a) => a instanceof CSSTransition)
            .map((a) => a.finished),
        );
      });
    if (process.env.CW_SHOTS)
      await page.screenshot({
        path: process.env.CW_SHOTS + "/cw-" + name + ".png",
      });
  };
  await page.clock.setFixedTime(new Date("2026-12-08T10:00:00-05:00"));
  const button = (name) => page.getByRole("button", { name, exact: true });
  const click = (name) => button(name).click();
  const credentials = async (value = password) => {
    await page.getByLabel("Email", { exact: true }).fill(email);
    await page.locator("input[name=password]").fill(value);
  };
  const locked = async () => {
    await button("Log in").waitFor();
    await page.keyboard.press("Escape");
    assert.equal(
      await page.locator("cw-map, cw-settings, cw-garage").count(),
      0,
    );
    assert.equal(await button("Continue offline").count(), 0);
  };
  const notFound = async () => {
    await page
      .getByRole("heading", { name: "You’ve been curbstopped." })
      .waitFor();
    assert.equal(await page.locator(".plate strong").textContent(), "404");
    await page.getByRole("link", { name: "Back home" }).click();
    await page.waitForURL(url + "/");
  };
  await page.goto(url + "/#missing");
  await notFound();
  await locked();
  await page.goto(url + "/#vehicles");
  await locked();
  await shot("login");
  const readPolicy = async (name, heading) => {
    const from = page.url();
    await click(name);
    const reader = page.getByRole("dialog", { name, exact: true });
    await reader.getByRole("heading", { name: heading }).waitFor();
    assert.equal(await reader.locator("a").count(), 0);
    await shot(name === "Privacy Policy" ? "privacy" : "terms");
    await reader.getByRole("button", { name: "Done" }).click();
    await reader.waitFor({ state: "hidden" });
    assert.equal(page.url(), from);
    assert.equal(ctx.pages().length, 1);
  };
  await readPolicy("Privacy Policy", "Vehicles and tickets");
  await click("Forgot password?");
  await click("I already have a code");
  await page.getByLabel("8-digit code").waitFor();
  await click("Back to login");
  if (!process.env.PWA_URL) {
    await credentials("wrong");
    await click("Log in");
    await page
      .getByRole("alert")
      .filter({ hasText: "Invalid email" })
      .waitFor();
    await locked();
  }
  await page.goto(url + "/#signup");
  await page.getByLabel("First name").fill("Test");
  await page.getByLabel("Last name").fill("Driver");
  await shot("signup");
  await credentials();
  await click("Sign up");
  await page.locator("cw-map").waitFor();
  // Check the entire map screen, including any temporary sibling overlays.
  assert.doesNotMatch(
    await page.locator("main").textContent(),
    /OpenStreetMap|OpenFreeMap|OpenMapTiles/,
  );
  await shot("map-startup");
  await page.getByText("Marshall St", { exact: true }).first().waitFor();
  assert.equal(page.url(), url + "/");
  await page.waitForFunction(() => navigator.serviceWorker?.controller != null);
  await page.locator(".maplibregl-canvas, .map-base[tabindex]").waitFor();
  const webgl = !!(await page.locator(".maplibregl-canvas").count());
  await checkBase(webgl);
  if (webgl) assert.ok(tileCount() > 0);
  await page.evaluate(() => (location.hash = "settings/no-such-page"));
  await notFound();
  await page.getByText("Marshall St", { exact: true }).first().waitFor();
  page.on("response", (r) => {
    if (r.status() >= 400) console.log(r.status(), r.url());
  });
  const see = (text) =>
    page
      .getByText(text, { exact: true })
      .first()
      .waitFor()
      .catch(async (err) => {
        console.log(
          page.url(),
          await page.evaluate(() => [
            Date.now(),
            document.body.innerText.slice(0, 500),
          ]),
        );
        throw err;
      });
  await click("Use my location");
  await page.locator(".gps").waitFor();
  await click("4 hr");
  const snapshot = JSON.parse(
    await readFile("../ios/CurbWatch/Resources/syracuse-risk.json"),
  );
  if (snapshot.coverageEnd === "2026-12-09") {
    await see("38%");
    await page.getByText(/20 of the last 52/).waitFor();
  }
  for (const [name, width, height] of [
    ["desktop", 1280, 800],
    ["tablet", 820, 1024],
    ["phone", 390, 844],
    ["small", 320, 568],
  ]) {
    await page.setViewportSize({ width, height });
    await page.waitForFunction(
      (pad) => document.querySelector("cw-map>canvas").width === innerWidth + 2 * pad, mapPadding,
    );
    await page.locator(".dial").waitFor();
    assert.doesNotMatch(await page.locator("cw-map").innerText(), /OpenStreetMap|City of Syracuse Open Data/);
    const sheet = await page.locator(".tray").boundingBox();
    const rail = await page.locator(".rail").boundingBox();
    assert.equal(rail.x < sheet.x + sheet.width, width < 730);
    assert.ok(
      await page
        .locator(".sheet")
        .evaluate((el) => el.scrollWidth <= el.clientWidth),
    );
    await shot(name);
  }
  await page.setViewportSize({ width: 390, height: 844 });
  await page.locator(".more").click();
  const chart = page.getByRole("slider", { name: "Hour" });
  const checkRange = (time) =>
    chart.and(page.locator(`[aria-valuetext^="${time} · "]`)).waitFor();
  await chart.press("ArrowRight");
  await checkRange("11 AM – 12 PM");
  assert.equal(await chart.getAttribute("aria-valuenow"), "11");
  const widths = await chart
    .locator("i")
    .evaluateAll((bars) =>
      bars.map((bar) => bar.getBoundingClientRect().width),
    );
  assert.equal(widths.length, 24);
  assert.ok(widths.every((width) => width > 0));
  assert.equal((await chart.textContent()).trim(), "");
  await chart.press("Shift+ArrowLeft");
  await checkRange("10 AM – 12 PM");
  await click("Now");
  await checkRange("10 AM – 11 AM");
  const box = await chart.boundingBox();
  const moveToHour = (h) =>
    page.mouse.move(
      box.x + ((h + 0.5) / 24) * box.width,
      box.y + box.height / 2,
    );
  await moveToHour(13);
  await page.mouse.down();
  await moveToHour(10);
  await page.mouse.up();
  await moveToHour(5);
  await checkRange("10 AM – 2 PM");
  assert.equal(await page.evaluate(() => getSelection().toString()), "");
  if (snapshot.coverageEnd === "2026-12-09") {
    assert.equal(
      await chart.getAttribute("aria-valuetext"),
      "10 AM – 2 PM · 38%",
    );
    await see("Ticketed on 20 of 52 Tuesdays");
    assert.ok(
      (await chart.locator("i").nth(13).boundingBox()).height >
        (await chart.locator("i").nth(10).boundingBox()).height,
    );
  }
  assert.doesNotMatch(await page.locator(".sheet").innerText(), /Past block activity/);
  await shot("chart");
  await page.locator("button.more").click();
  await button("Sunday 8 AM").waitFor();
  assert.equal(await page.locator(".week button").count(), 7 * 24);
  assert.doesNotMatch(await page.locator(".week").textContent(), />/);
  await click("Sunday 8 AM");
  await see("Sunday · 8 AM");
  await click("Show summary");
  await click("Change");
  if (!process.env.PWA_URL) {
    await button("Syracuse").waitFor();
    assert.equal(await button("New York City").count(), 0);
  }
  await page.getByRole("searchbox").fill("marsh");
  await click("Marshall St");
  await page
    .getByRole("button", { name: /100 block/ })
    .first()
    .click();
  await click("Show summary");
  await click("Parked");
  await shot("before");
  await page.locator(".park").click();
  await see("4h 0m");
  await page.locator("button.more").click();
  await checkRange("10 AM – 11 AM");
  await chart.press("Shift+ArrowRight");
  await checkRange("10 AM – 12 PM");
  await click("Show summary");
  await see("4h 0m");
  await click("Add 1 hr");
  await see("5h 0m");
  await click("Find Car");
  await page.keyboard.press("Escape");
  await page.locator(".timer").waitFor();
  await ctx.setOffline(true);
  await see("Offline · saves unavailable");
  await click("Expand panel");
  await see("5h 0m");
  await click("Find Car");
  await shot("parked");
  // A cached app shell alone must never unlock the garage or timer.
  await page.reload();
  await locked();
  await button("Retry").waitFor();
  // If the browser never reported being offline, it may skip an online event.
  const needsRetry = await page.evaluate(() => navigator.onLine);
  const verified = page.waitForResponse("**/web/bootstrap/");
  await ctx.setOffline(false);
  if (needsRetry) await click("Retry");
  assert.ok((await verified).ok());
  await see("5h 0m");
  if (!process.env.PWA_URL) {
    // Exercise the permission choices without showing an OS prompt or sending push.
    await page.evaluate(() => {
      window.reminderTest = { prompts: 0, alerts: [] };
      Object.defineProperty(window, "Notification", {
        configurable: true,
        value: {
          permission: "default",
          async requestPermission() {
            window.reminderTest.prompts++;
            if (window.reminderTest.prompts === 2) this.permission = "granted";
            return this.permission;
          },
        },
      });
      ServiceWorkerRegistration.prototype.showNotification = async (
        title,
        options,
      ) => {
        window.reminderTest.alerts.push({ title, ...options });
      };
    });
    await click("Profile and settings");
    const reminders = page.getByRole("checkbox", { name: "Parking reminders" });
    const prompts = () => page.evaluate(() => window.reminderTest.prompts);
    assert.equal(await prompts(), 0);
    await reminders.check();
    assert.equal(await prompts(), 1);
    await button("Allow browser notifications").scrollIntoViewIfNeeded();
    await shot("notification-request");
    await click("Allow browser notifications");
    await page.getByText(/Browser notifications are on/).waitFor();
    assert.equal(await prompts(), 2);
    assert.equal(await button("Enable background alerts").count(), 0);
    await shot("notifications-on");
    await click("Close settings");
    await page.clock.setFixedTime(new Date("2026-12-08T14:45:00-05:00"));
    await page.waitForFunction(() => window.reminderTest.alerts.length);
    const [alert] = await page.evaluate(() => window.reminderTest.alerts);
    assert.equal(alert.title, "CurbWatch");
    assert.equal(alert.data, "parked");
    assert.equal(alert.tag, "parking-ending");
    assert.match(alert.body, /15 minutes/);
    assert.doesNotMatch(alert.body, /Marshall/);
    await click("Profile and settings");
    await reminders.uncheck();
    await page.evaluate(() => (Notification.permission = "denied"));
    await reminders.check();
    await page.getByText(/change this site’s permissions/).waitFor();
    assert.equal(await prompts(), 2);
    await click("Close settings");
    await page.clock.setFixedTime(new Date("2026-12-08T15:00:00-05:00"));
    await see("Time’s up on Marshall St");
    assert.equal(
      await page.evaluate(() => window.reminderTest.alerts.length),
      1,
    );
  }
  await page.clock.setFixedTime(new Date("2026-12-08T15:01:00-05:00"));
  await page.reload();
  await click("Start Again");
  await see("5h 0m");
  await click("I’ve Left");
  await see("Parking for");
  await button("Change").waitFor();
  await page.waitForURL("**/#risk");
  // The initial search above covers a Syracuse-only server. Now offer both remote maps.
  cityCodes = [SYR, DC, DENVER, BOULDER, SPRINGS, MONTGOMERY, NYC, BUFFALO, HYATTSVILLE];
  await page.reload();
  await click("Profile and settings");
  await page.getByLabel("Appearance").selectOption("dark");
  assert.equal(await page.title(), "CurbWatch · Parking activity");
  assert.equal(page.url(), url + "/#settings/home");
  assert.equal(
    await page.getByLabel("Save new parking to my account").count(),
    0,
  );
  await shot("settings");
  const settings = page.locator("cw-settings");
  assert.doesNotMatch(await settings.innerText(),
    /Data & privacy|Notifications|Nearby streets sends|OpenFreeMap|Add to Home Screen|Colorado parking tickets/);
  await settings.getByRole("button", { name: /Use Nearby streets|Stop sharing location/ }).waitFor();
  await readPolicy("Terms and Conditions", "Ticket checks and vehicle monitoring");
  assert.equal(await settings.locator("a").count(), 0);
  await shot("legal-links");
  if (!process.env.PWA_URL) {
    await page
      .locator("dialog")
      .getByRole("button", { name: "Report a bug" })
      .click();
    await settings.getByText(/Bug reporting is unavailable/).waitFor();
    assert.equal(await settings.locator("a").count(), 0);
    assert.equal(await button("Send report").count(), 0);
    await click("Back to settings");
  }
  await click("API & MCP");
  await see("Create an API key");
  if (!process.env.PWA_URL) {
    const form = page.locator("cw-developer");
    await form.getByLabel("List vehicles").check();
    const ny = form.getByLabel("NY ABC123", { exact: true });
    const pa = form.getByLabel("PA ABC123", { exact: true });
    await ny.waitFor();
    assert.equal(await form.getByRole("checkbox", { name: /ABC123/ }).count(), 2);
    assert.ok(await ny.isChecked());
    assert.ok(await pa.isChecked());
    await shot("api-plates");
    await pa.uncheck();
    await form.getByLabel("Current password").fill(password);
    await click("Create key");
    await click("Replace");
    assert.ok(await ny.isChecked());
    assert.ok(!(await pa.isChecked()));
    await form.getByRole("button", { name: "Cancel" }).click();
    await page.getByText("Connected MCP agents (0)").click();
    await see("https://api.example.invalid/mcp");
    await button("Copy MCP URL").waitFor();
    await shot("api-mcp");
  }
  await click("Back to settings");
  await click("Profile");
  await button("Save profile").waitFor();
  assert.equal(await button("API & MCP").count(), 0);
  await click("Back to settings");

  await click("Parking history");
  await see("Marshall St · 5 hr");
  assert.equal(await page.locator("dialog article").count(), 2);
  await click("Close settings");
  await shot("dark");
  if (!process.env.PWA_URL) {
    await page.emulateMedia({ reducedMotion: "reduce" });
    for (const [width, height, id, street] of [
      [390, 844, DENVER, "14TH ST"],
      [390, 844, BOULDER, "Walnut St"],
      [1280, 800, SPRINGS, "E Pikes Peak Ave"],
      // A cached DC overview can cover Bethesda. Test the empty county
      // response before visiting DC so the request is always necessary.
      [375, 812, MONTGOMERY, "Fairmont Ave"],
      [1280, 800, DC, "10th St NW"],
      [320, 568, NYC, "W 40 St"],
      [390, 844, HYATTSVILLE, "W City Ave"],
      [390, 844, BUFFALO, "Main St"],
    ]) {
      await page.setViewportSize({ width, height });
      await page.waitForFunction(
        (pad) => document.querySelector("cw-map>canvas").width === innerWidth + 2 * pad, mapPadding,
      );
      const map = page.locator(".maplibregl-canvas, .map-base[tabindex]");
      await map.focus();
      for (let n = 0; n < 4; n++) {
        await page.keyboard.press("-");
        await page.evaluate(() => new Promise(requestAnimationFrame));
      }
      await click("Show all");
      await button("Explore Buffalo").waitFor();
      assert.doesNotMatch(await page.locator("cw-map").innerText(), /Natural Earth|U.S. Census Bureau/);
      await button("Explore Washington, DC").waitFor();
      await button("Explore New York City").waitFor();
      assert.equal(await page.locator(".blade").count(), 0);
      await shot("cities-" + width);
      if (id === HYATTSVILLE) {
        await page.locator(".city-picker").getByRole("button", { name: places[id].name }).click();
      } else await click("Explore " + places[id].name);
      await page.locator(".blade").filter({ hasText: street }).waitFor();
      assert.doesNotMatch(await page.locator("cw-map").innerText(), /Test data/);
      await page
        .locator(".eyebrow")
        .filter({ hasText: places[id].name })
        .waitFor();
      if (id === BOULDER || id === SPRINGS || id === HYATTSVILLE) {
        await page.getByRole("heading", { name: "This city has no data available." }).waitFor();
        assert.equal(await page.locator("cw-hourly-chart, .dial, .facts").count(), 0);
        if (id === HYATTSVILLE) {
          // The selected road must use the opaque gray focus stroke.
          await page.waitForFunction(() => {
            const canvas = document.querySelector("cw-map>canvas");
            const { data } = canvas.getContext("2d").getImageData(0, 0, canvas.width, canvas.height);
            for (let i = 0; i < data.length; i += 4)
              if (data[i] === 133 && data[i+1] === 137 && data[i+2] === 144 && data[i+3] === 255)
                return true;
            return false;
          });
        }
        await shot(id.slice(6));
        assert.equal(await button("Look up parking tickets").count(), 0);
        await click("Vehicles");
        await button("Add").waitFor();
        await button("Ticket monitoring").waitFor();
        assert.equal(await page.locator("cw-garage a").count(), 0);
        assert.doesNotMatch(await page.locator("cw-garage").innerText(), /Colorado parking tickets|nCourt/);
        await shot(id.slice(6) + "-vehicles");
        await click("Ticket risk");
      }
      if (id === DENVER) {
        assert.equal(new URL(page.url()).origin, url);
        assert.match(await page.title(), /CurbWatch/);
        assert.equal(await page.locator("vite-error-overlay, webpack-dev-server-client-overlay").count(), 0);
        await page.getByRole("heading", { name: "Street sweeping" }).waitFor();
        assert.equal(await page.locator("cw-hourly-chart, .dial").count(), 0);
        assert.equal(await page.locator(".sweep a").count(), 0);
        await shot("denver");
        await click("Citywide tickets");
        await page.getByRole("heading", { name: /tickets citywide/ }).waitFor();
        await page.setViewportSize({ width: 1280, height: 800 });
        await shot("denver-summary");
        await click("Vehicles");
        await button("Add").waitFor();
        await button("Ticket monitoring").waitFor();
        assert.equal(await page.locator("cw-garage a").count(), 0);
        assert.doesNotMatch(await page.locator("cw-garage").innerText(), /Colorado parking tickets|nCourt/);
        await shot("denver-vehicles");
        await click("Parked");
        await see("Check signs for sweeping times on your side of the street.");
        await click("Ticket risk");
      }
      if (id === MONTGOMERY) {
        await page.locator(".weekday-counts").waitFor();
        assert.equal(await page.locator(".weekday-counts b").count(), 7);
        assert.equal(await page.locator("cw-hourly-chart, .dial").count(), 0);
        await shot("bethesda");
        await click("Vehicles");
        testingCounty = true;
        await click("Montgomery County ticket history");
        const countyForm = page.locator("dialog");
        await countyForm.getByRole("heading", { name: "Ticket history" }).waitFor();
        assert.equal(await countyForm.getByLabel("Vehicle").locator("option:checked").innerText(), "VA DEMO123");
        assert.match(await countyForm.getByLabel("Ticket location").locator("option:checked").innerText(), /Montgomery County/);
        await countyForm.getByText("50 of 51 saved tickets").waitFor();
        assert.equal(await countyForm.locator("a").count(), 0);
        await shot("county-history");
        await click("Load more tickets");
        await countyForm.getByText(/Couldn’t verify the ticket history/).waitFor();
        assert.equal(await countyForm.locator("article").count(), 50);
        await click("Retry");
        await countyForm.getByText("51 of 51 saved tickets").waitFor();
        assert.equal(await countyForm.locator("article").count(), 51);
        assert.equal(await button("Load more tickets").count(), 0);
        await click("Close settings");
        testingCounty = false;
        await click("Ticket risk");
        // County history stops at the downtown district. The base streets
        // on both sides of it must survive even an empty overview response.
        await page.setViewportSize({ width: 2000, height: 1040 });
        await click("Change");
        await page.getByRole("searchbox").fill("stanford");
        await click("Stanford St");
        await page.getByRole("button", { name: /4500 block/ }).click();
        await see("204 matched tickets");
        const checkCountyRoads = () =>
          page.waitForFunction(() => {
            const canvas = document.querySelector("cw-map>canvas");
            const g = canvas.getContext("2d");
            return [0.16, 0.79].every((fraction) => {
              const pixels = g.getImageData(
                canvas.width * fraction, canvas.height / 2 - 120, 200, 240,
              ).data;
              // Roads vary in brightness against the otherwise solid land.
              let min = 255, max = 0;
              for (let i = 0; i < pixels.length; i += 4) {
                min = Math.min(min, pixels[i]);
                max = Math.max(max, pixels[i]);
              }
              return max - min > 12;
            });
          });
        // Wait for each wider viewport before the next key or offline
        // transition. WebKit can combine key events during a zoom.
        for (const minWidth of [0.03, 0.05]) {
          const viewport = page.waitForResponse((response) => {
            if (!response.url().endsWith("/web/streets/viewport/")) return false;
            const { code, west, east } = response.request().postDataJSON();
            return code === MONTGOMERY && east - west > minWidth;
          });
          await map.press("-");
          assert.ok((await viewport).ok());
        }
        await checkBase(webgl);
        await shot("stanford");
        await ctx.setOffline(true);
        await see("Offline · saves unavailable");
        await checkBase(false);
        await checkCountyRoads();
        // The overview needs the city catalog as well as the basemap.
        // The offline canvas can be ready before WebKit goes back online.
        const catalog = page.waitForResponse("**/web/maps/catalog/");
        await ctx.setOffline(false);
        const coverage = await catalog;
        assert.ok(coverage.ok());
        assert.ok((await coverage.json()).cities.some(({ code }) => code === MONTGOMERY));
        await checkBase(webgl);
        await see("204 matched tickets");
        const [overview] = await Promise.all([
          page.waitForResponse((r) =>
            r.url().endsWith("/web/streets/overview/") &&
            r.request().postDataJSON().code === MONTGOMERY,
          ),
          map.press("-"),
          button("Explore Bethesda, MD").waitFor(),
        ]);
        assert.ok(overview.ok());
        await checkBase(webgl);
        await shot("bethesda-overview");
        await ctx.setOffline(true);
        await see("Offline · saves unavailable");
        await checkBase(false);
        await checkCountyRoads();
        await ctx.setOffline(false);
        await checkBase(webgl);
      }
      if (id === DC) {
        await page.setViewportSize({ width: 2519, height: 1380 });
        await page.waitForFunction(
          (pad) => document.querySelector("cw-map>canvas").width === innerWidth + 2 * pad, mapPadding,
        );
        await map.focus();
        // WebKit may coalesce consecutive key events before MapLibre finishes
        // the first zoom. Wait for that wider viewport before zooming again.
        const firstZoom = page.waitForResponse((response) => {
          if (!response.url().endsWith("/web/streets/viewport/")) return false;
          const { code, west, east } = response.request().postDataJSON();
          return code === DC && east - west > 0.04;
        });
        await page.keyboard.press("-");
        await firstZoom;
        await page.keyboard.press("-");
        await page.waitForFunction(() => {
          const canvas = document.querySelector("cw-map>canvas");
          const g = canvas.getContext("2d");
          return [0.08, 0.82].every((f) => {
            const pixels = g.getImageData(
              canvas.width * f,
              canvas.height / 2 - 50,
              260,
              50,
            ).data;
            for (let i = 0; i < pixels.length; i += 4)
              if (
                pixels[i + 1] > pixels[i] + 30 &&
                pixels[i + 1] > pixels[i + 2] + 5
              )
                return true;
            return false;
          });
        });
        assert.match(await page.locator(".blade").innerText(), /10th St NW/i);
        await shot("dc-zoom-out");
      }
      if (id === NYC) {
        const nextView = () =>
          page
            .waitForRequest("**/web/streets/overview/")
            .then((r) => r.postDataJSON());
        const checkEdges = () =>
          page.waitForFunction(() => {
            const canvas = document.querySelector("cw-map>canvas");
            const g = canvas.getContext("2d");
            const left = Math.round(canvas.getBoundingClientRect().left);
            return [5 - left, innerWidth - 6 - left].every((x) => {
              const pixels = g.getImageData(
                x,
                canvas.height / 2 - 24,
                1,
                48,
              ).data;
              for (let i = 0; i < pixels.length; i += 4)
                if (pixels[i] > pixels[i + 1] + 50) return true;
              return false;
            });
          });
        await map.focus();
        const first = nextView();
        for (let n = 0; n < 4; n++) {
          await page.keyboard.press("-");
          await page.evaluate(() => new Promise(requestAnimationFrame));
        }
        const initial = await first;
        assert.equal(initial.code, NYC);
        assert.ok(initial.west < -74 && initial.east > -73.97);
        await button("Show all").waitFor();
        // The first vector paint resets the cached canvas transform.
        await checkBase(webgl);
        await checkEdges();
        // A short drag moves the bitmap and city pin together, without losing
        // either screen edge. Hold briefly before release to avoid inertia.
        const marker = button("Explore New York City");
        const pin = await marker.boundingBox();
        await page.mouse.move(250, 140);
        await page.mouse.down();
        await page.mouse.move(202, 140, { steps: 6 });
        await page.waitForFunction((start) =>
          document.querySelector("cw-map>canvas").getBoundingClientRect().left < start - 25,
          -mapPadding,
        );
        await page.waitForTimeout(200);
        // Measure both positions in one frame before release can redraw the bitmap.
        const [shifted, moved] = await marker.evaluate((pin) => [
          document.querySelector("cw-map>canvas").getBoundingClientRect().x,
          pin.getBoundingClientRect().x,
        ]);
        await page.mouse.up();
        assert.ok(shifted < -mapPadding - 25);
        assert.ok(Math.abs(moved - pin.x - (shifted + mapPadding)) < 2);
        await checkEdges();
        await map.focus();
        const next = nextView();
        await page.keyboard.press("ArrowRight");
        await page.keyboard.press("ArrowRight");
        const strip = await next;
        assert.ok(strip.east > initial.east);
        assert.equal(strip.west, initial.east);
        await checkEdges();
        await shot("nyc-overview-pan");
      }
    }
    assert.deepEqual(areaRequests, [places[DENVER].point, places[BOULDER].point, places[SPRINGS].point, places[MONTGOMERY].point, places[DC].point, places[NYC].point, places[HYATTSVILLE].point, places[BUFFALO].point]);
    await shot("buffalo");
    await click("Vehicles");
    await button("Buffalo ticket history").waitFor();
    await button("Add").waitFor();
    await shot("buffalo-vehicles");
    await click("Buffalo ticket history");
    await see("No plates enrolled.");
    await click("Close settings");
    await click("Ticket risk");
    await page.setViewportSize({ width: 390, height: 844 });
    await click("Change");
    await click("Syracuse");
    await page.locator(".blade").filter({ hasText: "Marshall St" }).waitFor();
    await page.emulateMedia({ reducedMotion: "no-preference" });
  }
  await click("Vehicles");
  await see("No vehicles yet");
  await button("Ticket monitoring").waitFor();
  const vehicleLinks = page.locator("cw-garage").getByRole("link");
  assert.equal(await vehicleLinks.count(), 0);
  await shot("vehicles-empty");
  assert.equal(await button("Colorado parking tickets").count(), 0);
  await click("Ticket monitoring");
  await button("Authorize recurring checks").waitFor();
  assert.doesNotMatch(await settings.innerText(), /Monitored vehicles|Last success|failed checks/);
  assert.equal(await settings.getByLabel("City or county").count(), 0);
  await shot("ticket-monitoring");
  if (!process.env.PWA_URL) {
    testingEnrollment = true;
    await settings.getByLabel("Plate number").fill("check-1");
    await settings.getByLabel("License Type").selectOption("PAS");
    page.once("dialog", dialog => dialog.accept());
    await click("Authorize recurring checks");
    const stop = button("Stop monitoring NY CHECK1");
    await stop.waitFor();
    assert.equal(await settings.getByLabel("Vehicle").locator("option").count(), 1);
    assert.equal(await settings.getByRole("switch").isChecked(), false);
    await shot("one-plate");
    page.once("dialog", dialog => {
      assert.match(dialog.message(), /NY CHECK1.*Fort Collins.*T2/);
      return dialog.dismiss();
    });
    await click("Check Fort Collins once");
    assert.equal(fortCollinsSearches, 0);
    page.once("dialog", dialog => dialog.accept());
    await click("Check Fort Collins once");
    await settings.getByText(/Fort Collins found no matching vehicle/).waitFor();
    page.once("dialog", dialog => dialog.accept());
    await click("Check Fort Collins once");
    await settings.getByText(/couldn’t verify the result/).waitFor();
    assert.equal(await settings.getByText(/no matching vehicle/).count(), 0);
    page.once("dialog", dialog => dialog.accept());
    await click("Check Fort Collins once");
    await settings.getByText("Fort Collins search unavailable.").waitFor();
    assert.equal(await settings.getByText(/couldn’t verify the result/).count(), 0);
    assert.equal(fortCollinsSearches, 3);
    await settings.getByText("Additional permissions").click();
    page.once("dialog", dialog => {
      assert.match(dialog.message(), /Frederick.*Passport/);
      return dialog.dismiss();
    });
    await settings.getByRole("button", { name: /Authorize Frederick/ }).click();
    assert.equal(subscriptions.length, 2);
    page.once("dialog", dialog => dialog.dismiss());
    await stop.click();
    assert.equal(subscriptions.length, 2);
    page.once("dialog", dialog => dialog.accept());
    await stop.click();
    await stop.waitFor({state:"detached"});
    assert.equal(subscriptions.length, 0);
    testingEnrollment = false;
  }
  await click("Close settings");
  await page.evaluate(() => navigator.serviceWorker.dispatchEvent(
    new MessageEvent("message", { data: { page: "vehicles" } }),
  ));
  await page.waitForURL("**/#settings/tickets");
  await see("No plates enrolled.");
  await click("Close settings");
  await click("Add");
  const license = page.getByRole("combobox", {
    name: "License Type",
    exact: true,
  });
  assert.equal(await license.inputValue(), "PAS");
  const alerts = page.getByRole("switch", { name: "Monitoring notifications" });
  assert.equal(await alerts.isChecked(), true);
  assert.equal(
    await page.locator("cw-garage").getByRole("checkbox").count(),
    0,
  );
  assert.equal(
    await page
      .getByText(/authorized to monitor|Saving starts account monitoring/)
      .count(),
    0,
  );
  await shot("add");
  await alerts.uncheck();
  // Exercise the bundled OCR worker and English model with synthetic pixels.
  const photo = await page.evaluate(() => {
    const canvas = document.createElement("canvas");
    canvas.width = 850;
    canvas.height = 250;
    const g = canvas.getContext("2d");
    g.fillStyle = "#fff";
    g.fillRect(0, 0, 850, 250);
    g.fillStyle = "#111";
    g.textAlign = "center";
    g.font = "bold 137px sans-serif";
    g.fillText("TEST482", 425, 175);
    return canvas.toDataURL().split(",")[1];
  });
  await page.locator("input[type=file]").setInputFiles({
    name: "plate.png",
    mimeType: "image/png",
    buffer: Buffer.from(photo, "base64"),
  });
  const suggestion = page.getByRole("button", { name: /^[A-Z0-9]{5,9}$/ });
  await suggestion
    .first()
    .or(page.getByRole("alert"))
    .first()
    .waitFor({ timeout: 20000 });
  assert.equal(
    await page
      .getByRole("alert")
      .textContent({ timeout: 300 })
      .catch(() => ""),
    "",
  );
  await suggestion.first().click();
  assert.equal(await alerts.isChecked(), false);
  // In the optional Compose run, keep synthetic plate traffic on the same fixtures.
  if (process.env.PWA_URL) {
    await page.route("**/api/v1/web/account-data/", (route) =>
      route.fulfill({ json: database }),
    );
    for (const endpoint of ["vehicles/**", "garage-cars/**", "tickets/**"]) {
      await page.route("**/api/v1/web/" + endpoint, (route) => {
        const req = route.request();
        assert.ok(req.headers()["x-curbwatch-owner"]);
        return route.fulfill(
          garageResponse(new URL(req.url()).pathname, req.method(), req.postDataJSON()),
        );
      });
    }
  }
  await page.getByLabel("Plate number").fill("test-482");
  for (const [status, code, detail] of [
    [
      429,
      "plate_add_limit",
      "Plate addition limit reached. Try again in 15 minutes.",
    ],
    [409, "garage_capacity", "Remove a car from your garage."],
    [409, "plate_capacity", "Stop monitoring one plate in every city."],
  ]) {
    enrollmentFailure = { status, json: { code, detail } };
    await click("Save and monitor");
    await page.getByText(detail, { exact: true }).waitFor();
    assert.equal(await alerts.isChecked(), false);
    assert.equal(historyReads, 0, "No history before enrollment succeeds");
  }
  await click("Save and monitor");
  await page.getByText("Sample ticket").waitFor();
  assert.equal(await page.title(), "CurbWatch · Parking activity");
  assert.equal(new URL(page.url()).origin, new URL(url).origin);
  assert.equal(historyReads, 1);
  const ticketTags = page.locator(".ticket-row cw-ticket-status");
  assert.deepEqual(await ticketTags.allInnerTexts(), [
    "Pending",
    "Paid",
    "Dismissed",
    "Adjudication sustained",
  ]);
  assert.equal(
    await ticketTags.first().getAttribute("title"),
    "Adjudication pending",
  );
  await page.getByText("$40.00 pending · $40.00 paid", { exact: true }).waitFor();
  assert.equal(
    await page.locator(".ticket-row strong").first().innerText(),
    "$40.00",
  );
  assert.equal(await alerts.isChecked(), false);
  await shot("detail");
  async function saveAlerts(enabled) {
    // The checkbox changes before Angular disables it for the pending save.
    const saved = page.waitForResponse(
      r => r.url().endsWith("/vehicles/" + registration.id + "/") &&
        r.request().method() === "PATCH",
    );
    await alerts.setChecked(enabled);
    assert.equal((await saved).status(), 200);
    await page.locator(
      "cw-vehicle-notifications input:enabled" + (enabled ? ":checked" : ":not(:checked)"),
    ).waitFor();
    assert.equal(registration.notifications_enabled, enabled);
  }
  await saveAlerts(true);
  await page.getByLabel("Vehicle name (optional)").fill("Test car");
  assert.ok(await page.getByLabel("Registration state").isDisabled());
  await click("Save");
  await page.locator(".cardrow").first().click();
  assert.equal(await alerts.isChecked(), true);
  rejectChange = true;
  await alerts.click();
  await page
    .getByText("Couldn’t save monitoring notifications. Try again.")
    .waitFor();
  assert.equal(await alerts.isChecked(), true);
  rejectChange = false;
  await saveAlerts(false);
  await click("Back");
  await page.locator(".cardrow").first().click();
  assert.equal(await alerts.isChecked(), false);
  await page.getByText("Sample ticket").click();
  assert.equal(
    await page.locator(".ticket-meta cw-ticket-status").innerText(),
    "Adjudication pending",
  );
  await see("This ticket is contested. Syracuse hasn’t reported a decision yet.");
  assert.equal(await page.locator("cw-garage .row b").last().innerText(), "$40.00");
  await shot("pending-ticket");
  await click("Show on Map");
  await click("Ticket risk");
  await page.locator('button[aria-label="Vehicles"][aria-pressed="false"]').waitFor();
  assert.equal(await page.locator(".rail .owed").count(), 0);
  await click("Vehicles");
  await page.locator(".cardrow").first().waitFor();
  assert.equal(await vehicleLinks.count(), 0);
  await page.locator(".cardrow").getByText("$40.00 pending").waitFor();
  await shot("vehicles-saved");
  await click("Ticket monitoring");
  await click("Ticket history");
  await see("4 of 4 saved tickets");
  await page.locator("cw-settings").getByText("Adjudication pending", { exact: true }).waitFor();
  await click("Back to settings");
  await button("Stop monitoring NY TEST482").waitFor();
  assert.equal(await alerts.isChecked(), false);
  await saveAlerts(true);
  await click("Close settings");
  await page.locator(".cardrow").first().click();
  assert.equal(await alerts.isChecked(), true);
  await click("Back");
  await click("Add");
  assert.equal(await alerts.isChecked(), true);
  await click("Back");
  const beforeRefresh = historyReads;
  // A decision on the same ticket moves the balance from pending to owed.
  fixture.tickets[0].status_id = 16;
  fixture.tickets[0].status = "Adjudication sustained";
  const refreshed = page.waitForResponse(r => r.url().includes("/garage-cars/") && r.request().method() === "PUT");
  await click("Refresh history");
  await refreshed;
  assert.equal(historyReads, beforeRefresh + 1);
  await page.locator(".cardrow").getByText("$40.00 owed").waitFor();
  await page.locator(".cardrow").first().click();
  await page.getByText("Sample ticket").waitFor();
  assert.equal(await ticketTags.first().innerText(), "Owed");
  assert.equal(
    await ticketTags.first().getAttribute("title"),
    "Adjudication sustained",
  );
  await click("Back");
  if (!process.env.PWA_URL) {
    assert.equal(enrollments, 0);
    assert.equal(database.cars.length, 1);
    assert.equal(database.profile.theme, "dark");
    if (await page.evaluate(() => !!indexedDB.databases))
      assert.equal(
        await page.evaluate(async () =>
          (await indexedDB.databases()).some((d) =>
            d.name?.startsWith("curbwatch-pwa-"),
          ),
        ),
        false,
      );
    await page.reload();
    await page.locator(".cardrow").first().waitFor();
    await click("Add");
    await page.getByLabel("Plate number").fill("new-731");
    await page.getByLabel("Registration state").selectOption("PA");
    await page.getByLabel("License Type").selectOption("COM");
    assert.equal(await alerts.isChecked(),true);
    await alerts.press("Space");
    assert.equal(await alerts.isChecked(),false);
    await alerts.press("Space");
    await click("Save and monitor");
    await see("Retry enrollment");
    await click("Save and monitor");
    await see("Waiting for the first scheduled check.");
    assert.equal(enrollments, 2);
    assert.equal(historyReads, beforeRefresh + 1);
  }
  const paths = await page.evaluate(async () =>
    Promise.all(
      (await (await caches.open((await caches.keys())[0])).keys()).map(
        (r) => new URL(r.url).pathname,
      ),
    ),
  );
  assert.ok(
    !paths.includes("/syracuse.json") &&
      !paths.includes("/region.json") &&
      !paths.includes("/bethesda-context.json") &&
      !paths.some((p) => p.startsWith("/api/") || p.endsWith(".pbf")),
  );
  if (process.env.PWA_URL) {
    await click("Ticket risk");
    const catalog = await ctx.request.get(url + "/api/v1/web/cities/");
    assert.ok(catalog.ok());
    const codes = new Set((await catalog.json()).results.map((c) => c.code));
    for (const [code, label, shotName] of [
      ["us-ny-new-york-city", "New York City", "nyc"],
      ["us-dc-washington", "Washington, DC", "dc"],
    ]) {
      await click("Search streets");
      if (codes.has(code)) {
        await click(label);
        await page.locator(".eyebrow").filter({ hasText: label }).waitFor();
        await shot(shotName);
      } else {
        assert.equal(await button(label).count(), 0);
        await click("Close search");
      }
    }
    await click("Profile and settings");
    await page.locator(".account-head").click();
    await page.getByText(email, { exact: true }).first().waitFor();
    assert.ok(
      (await ctx.cookies()).find(
        (c) => c.name === "__Host-curbwatch" && c.httpOnly && c.secure,
      ),
    );
    await click("Back to settings");

    await click("Close settings");
    await click("Parked");
    const uploaded = page.waitForResponse(
      (r) =>
        r.url().endsWith("/web/parking/") && r.request().method() === "POST",
    );
    await page.locator(".park").click();
    const upload = await uploaded;
    assert.ok(upload.ok(), await upload.text());
    await page.reload();
  }
  await click("Profile and settings");
  await page.locator(".account-head").click();
  await page.getByText(email, { exact: true }).first().waitFor();
  if(!process.env.PWA_URL){
    await click("Back to settings");
    await page.locator("details.offline-maps summary").click();
    await click("Download all maps");
    await page.getByText("All maps up to date.").waitFor();
    assert.equal(await page.locator(".offline-maps .row small").count(),catalog.cities.length);
    await shot("downloaded");
    await click("Close settings");
    await click("Ticket risk");
    await ctx.setOffline(true);
    await page.getByText(/Offline · Saved/).waitFor();
    await click("Search streets");
    await page.locator(".sheet .cities button").filter({hasText:places[BOULDER].name}).click();
    await page.locator(".blade").filter({hasText:"Offline Avenue"}).waitFor();
    await shot("saved-city");
    await ctx.setOffline(false);
    await click("Profile and settings");
    await page.locator(".account-head").click();
  }
  const second = await ctx.newPage();
  await second.goto(url + "/#settings/account");
  await second.getByText(email, { exact: true }).waitFor();
  await click("Sign out");
  await locked();
  await second.getByRole("heading", { name: "Log in" }).waitFor();
  await second.close();
  assert.ok(!(await ctx.cookies()).some((c) => c.name === "__Host-curbwatch"));
  await page.goto(url + "/#settings/account");
  await locked();
  await click("Sign up");
  await see("Create your account");
  await click("Log in");
  await button("Forgot password?").waitFor();
  await credentials();
  const login = page.waitForResponse("**/web/auth/login/");
  await page.locator('button[type="submit"]').click();
  assert.ok((await login).ok());
  await see(email);
  assert.equal(page.url(), url + "/#settings/account");
  await ctx.clearCookies();
  assert.equal(await button("Notifications").count(), 0);
  await click("Ticket monitoring");
  await locked();
  if (!process.env.PWA_URL) {
    for (const name of ["session_started", "activity_viewed", "vehicles_opened", "parking_choice"])
      assert.ok(observed.has(name), "missing observation " + name);
  }
  console.log("Browser checks passed for " + url);

  assert.deepEqual(errors, []);
} finally {
  await browser.close();
  tileServer.close();
  server.close();
}
