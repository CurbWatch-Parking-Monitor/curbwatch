import { chromium } from "playwright";
import { build } from "esbuild";
import { readFile, mkdir, writeFile } from "node:fs/promises";
import { join } from "node:path";
import assert from "node:assert/strict";
import { cityView, viewBounds } from "../../src/region.ts";

const [input, out] = process.argv.slice(2);
assert(
  input && out,
  "Pass the profile JSONL file and a temporary output directory",
);
const runs = Number(process.env.RUNS || 3);
const frames = Number(process.env.FRAMES || 30);
const modes = process.env.EXTRA
  ? ["uncapped", "streets", "flat", "hotspots"]
  : ["base", "streets", "blur", "cached", "grid", "translate"];
assert(
  runs > 0 && frames > 0 && Number.isInteger(runs) && Number.isInteger(frames),
);
const region = JSON.parse(await readFile("../backend/map_context/region.json", "utf8"));
const data = (await readFile(input, "utf8"))
  .trim()
  .split("\n")
  .map((s) => JSON.parse(s));
for (const scene of data) {
  const { code, day, start, count, ...bounds } = scene.bounds;
  const view = viewBounds(
    scene.center,
    scene.zoom,
    scene.width,
    scene.height,
    96,
  );
  assert.deepEqual(cityView(code, view), { code, ...bounds });
  assert.deepEqual([day, start, count], [1, 10, 2]);
  assert(scene.lines >= scene.blocks && scene.blocks > 0);
  assert.equal(scene.grid.length, scene.gridCells);
  const highCells = scene.grid.filter((c) => c[5]);
  scene.highCells = highCells.length;
  scene.outnumbered = highCells.filter(
    (c) => c[5] < Math.max(c[3], c[4]),
  ).length;
  assert.equal(
    scene.grid.reduce(
      (sum, row) => sum + row.slice(2).reduce((a, b) => a + b, 0),
      0,
    ),
    scene.blocks,
  );
}
const { outputFiles } = await build({
  entryPoints: ["tests/performance/draw.ts"],
  platform: "browser",
  bundle: true,
  write: false,
  external: ["maplibre-gl"],
  format: "iife",
  globalName: "replay",
  minify: true,
  define: { ngDevMode: "false" },
});
await mkdir(out, { recursive: true });
const browser = await chromium.launch({
  executablePath: process.env.CHROMIUM_PATH,
});
const system = await browser.newBrowserCDPSession();
const cpu = async () =>
  (await system.send("SystemInfo.getProcessInfo")).processInfo.reduce(
    (sum, p) => sum + p.cpuTime,
    0,
  );
const results = [];
const avg = (a) => a.reduce((s, n) => s + n, 0) / a.length;
try {
  const { gpu } = await system.send("SystemInfo.getInfo");
  await writeFile(
    join(out, "renderer.json"),
    JSON.stringify(
      {
        browser: browser.version(),
        renderer: gpu.auxAttributes?.glRenderer,
        canvas: gpu.featureStatus?.["2d_canvas"],
        webgl: gpu.featureStatus?.webgl,
        rasterization: gpu.featureStatus?.rasterization,
      },
      null,
      2,
    ),
  );
  for (const { streets, grid, ...scene } of data) {
    const rates = process.env.CPU
      ? process.env.CPU.split(",").map(Number)
      : scene.name === "desktop"
        ? [1, 4]
        : [4];
    for (const rate of rates) {
      assert(Number.isFinite(rate) && rate >= 1);
      const { width, height, dpr, zoom, name } = scene;
      const page = await browser.newPage({
        viewport: { width, height },
        deviceScaleFactor: dpr,
      });
      const cdp = await page.context().newCDPSession(page);
      await page.setContent(
        "<style>body{margin:0;overflow:hidden}#map{display:block;width:100vw;height:100vh}</style><canvas id=map></canvas>",
      );
      await page.addScriptTag({ content: outputFiles[0].text });
      await page.evaluate(
        (args) => replay.load(...args),
        [
          {
            ...scene,
            streets: JSON.stringify(streets),
            grid: JSON.stringify(grid),
          },
          region,
        ],
      );
      await cdp.send("Emulation.setCPUThrottlingRate", { rate });
      await cdp.send("Performance.enable");
      const task = async () =>
        (await cdp.send("Performance.getMetrics")).metrics.find(
          (m) => m.name === "TaskDuration",
        ).value;
      const row = { scene, rate, version: browser.version(), samples: [] };
      results.push(row);
      for (let run = 0; run < runs; run++) {
        for (let j = 0; j < modes.length; j++) {
          const mode =
            modes[(j + (process.env.EXTRA ? 1 : 2) * run) % modes.length];
          const setup = await page.evaluate((m) => replay.prepare(m), mode);
          await page.evaluate(() => replay.pan(4));
          const start = await cpu(),
            before = await task();
          const { frame, submit } = await page.evaluate(
            (n) => replay.pan(n),
            frames,
          );
          const mainMs = 1000 * ((await task()) - before),
            cpuMs = 1000 * ((await cpu()) - start);
          row.samples.push({ run, mode, setup, frame, submit, mainMs, cpuMs });
          console.log(
            name,
            zoom,
            rate,
            mode,
            run,
            "ms/frame",
            avg(frame).toFixed(1),
            "submit",
            avg(submit).toFixed(1),
            "CPU",
            (cpuMs / frames).toFixed(1),
          );
        }
      }
      await writeFile(
        join(out, "metrics.json"),
        JSON.stringify(results, null, 2),
      );
      // Capture after all timing runs so readback doesn't affect rasterization.
      if (process.env.SHOTS && rate === rates[0])
        for (const mode of modes) {
          await page.evaluate((m) => replay.prepare(m), mode);
          await page.screenshot({
            path: join(out, [name, zoom, mode].join("-") + ".png"),
            scale: "css",
          });
        }
      await page.close();
    }
  }
} finally {
  await browser.close();
}
