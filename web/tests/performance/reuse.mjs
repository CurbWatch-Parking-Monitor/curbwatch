// Run only against a disposable local stack with a fresh Redis and the NYC seed.
// Four synthetic accounts, each with its own session and CSRF token.
import assert from "node:assert/strict";
import { NYC } from "../../src/risk.ts";

const { origin, hostname } = new URL(process.argv[2]);
assert(["127.0.0.1", "localhost", "[::1]"].includes(hostname));

async function account() {
  const cookies = new Map();
  async function send(path, data) {
    const headers = {
      origin,
      "Content-Type": "application/json",
      "Accept-Encoding": "gzip",
      Cookie: [...cookies].map(([key, value]) => key + "=" + value).join("; "),
    };
    if (data) headers["X-CSRFToken"] = cookies.get("csrftoken");
    const start = performance.now();
    const response = await fetch(origin + "/api/v1/web/" + path + "/", {
      method: data ? "POST" : "GET",
      headers,
      body: JSON.stringify(data),
      redirect: "error",
    });
    const bytes = await response.arrayBuffer();
    const ms = Math.round(performance.now() - start);
    assert(response.ok, path + " returned " + response.status);
    for (const cookie of response.headers.getSetCookie()) {
      const [name, value] = cookie.split(";")[0].split("=");
      cookies.set(name, value);
    }
    return { bytes, ms, headers: response.headers };
  }
  await send("bootstrap");
  await send("auth/signup", {
    email: crypto.randomUUID() + "@example.invalid",
    first_name: "Example",
    last_name: "Driver",
    password: crypto.randomUUID() + "!aZ9",
  });
  return send;
}

const drivers = await Promise.all(Array.from({ length: 4 }, account));
async function view(i, start) {
  // Each rectangle differs, but all cover the published NYC street extent.
  const result = await drivers[i % drivers.length]("streets/overview", {
    code: NYC,
    west: -74.27 + i * 0.001,
    east: -73.69 - i * 0.001,
    south: 40.48 + i * 0.001,
    north: 40.93 - i * 0.001,
    day: 1,
    start,
    count: 2,
  });
  assert.equal(result.headers.get("cache-control"), "private, no-store");
  assert.equal(result.headers.get("content-encoding"), "gzip");
  return result;
}

for (const start of [10, 11, 12]) {
  let expected;
  const times = [];
  for (let i = 0; i < 9; i++) {
    const { bytes, ms } = await view(i, start);
    const paths = JSON.parse(new TextDecoder().decode(bytes));
    assert(
      paths.unrated.length +
        paths.low.length +
        paths.moderate.length +
        paths.high.length >
        0,
    );
    const groups = Object.values(paths).map((path) => path.split("M").sort());
    if (expected) assert.deepEqual(groups, expected);
    else expected = groups;
    times.push(ms);
  }
  const burst = await Promise.all(drivers.map((_, i) => view(i + 4, start)));
  console.log({
    start,
    firstMs: times[0],
    secondMs: times[1],
    repeatMedianMs: times.slice(2).toSorted((a, b) => a - b)[3],
    concurrentMs: burst.map(({ ms }) => ms),
  });
}
