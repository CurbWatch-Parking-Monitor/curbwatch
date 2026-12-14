const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const { test } = require("node:test");
const { runInNewContext } = require("node:vm");

const source = readFileSync(join(__dirname, "../landing/monitoring.js"), "utf8");

// Run the actual bootstrap with a stub SDK and no network access.
async function options(host, config) {
  const location = new URL("https://" + host);
  const window = new EventTarget();
  const document = new EventTarget();
  document.currentScript = { src: new URL("/monitoring.js", location).href };
  document.createElement = () => ({});
  document.head = { append: script => script.onload() };
  const fetch = async () => ({ ok: true, json: () => ({ dsn: "stub", ...config }) });
  let result;
  window.Sentry = { init(value) { result = value; }, setTag() {} };
  runInNewContext(source, { window, document, location, fetch, URL, AbortSignal });
  await new Promise(resolve => setImmediate(resolve));
  return result;
}

test("local previews stay in development even with production settings", async () => {
  for (const host of ["localhost:4174", "127.0.0.1", "[::1]", "192.168.1.2", "demo.local"]) {
    const result = await options(host, { environment: "production" });
    assert.equal(result.environment, "development", host);
    assert.equal(result.release, "curbwatch-landing@local", host);
  }
});

test("public CurbWatch hosts report production without a local release", async () => {
  for (const host of ["curbwatch.io", "www.curbwatch.io", "api.curbwatch.io"]) {
    const result = await options(host, { environment: "development" });
    assert.equal(result.environment, "production", host);
    assert.equal(result.release, undefined, host);
  }
});

test("other hosts default to development and respect explicit deployment settings", async () => {
  assert.equal((await options("preview.curbwatch.io")).environment, "development");
  const result = await options("custom.example", { environment: "production", release: "web@1" });
  assert.equal(result.environment, "production");
  assert.equal(result.release, "web@1");
});
