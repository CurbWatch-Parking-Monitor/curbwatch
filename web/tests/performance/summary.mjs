// Read one run without launching a browser. Report times in milliseconds.
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import assert from "node:assert/strict";
import sharp from "sharp";

const dir = process.argv[2];
assert(dir, "Pass the output directory from run.mjs");
const rows = JSON.parse(await readFile(join(dir, "metrics.json"), "utf8"));
const mean = (values) => values.reduce((sum, v) => sum + v, 0) / values.length;
const sorted = (values) => values.toSorted((a, b) => a - b);
function median(values) {
  const a = sorted(values);
  return (a[Math.floor(a.length / 2)] + a[Math.floor((a.length - 1) / 2)]) / 2;
}
const round = (n) => Math.round(n * 10) / 10;
function table(header, rows) {
  console.log("| " + header.join(" | ") + " |");
  console.log("|" + header.map(() => "---").join("|") + "|");
  for (const row of rows) console.log("| " + row.join(" | ") + " |");
  console.log("");
}
const key = (s) => s.name + " " + s.zoom;
const scenes = new Map(rows.map(({ scene: s }) => [key(s), s]));
const wall = (s, mode) => round(median(s.timings[mode].map((t) => t[0])));
console.log("Chromium", rows[0].version, "\n");
if (rows[0].scene.highCells !== undefined)
  table(
    [
      "NYC",
      "High blocks",
      "Cells with high activity",
      "Of those, cells where low or moderate outnumbers high",
    ],
    Array.from(scenes, ([name, s]) => [
      name,
      s.counts[3],
      s.highCells,
      s.outnumbered,
    ]),
  );
table(
  [
    "NYC",
    "Blocks",
    "Cells",
    "Street ms",
    "Python ms",
    "Python without score ms",
    "Grid ms",
    "Street gzip B",
    "Grid gzip B",
  ],
  Array.from(scenes, ([name, s]) => [
    name,
    s.blocks,
    s.gridCells,
    wall(s, "streets"),
    s.timings.python ? wall(s, "python") : "—",
    wall(s, "noScore"),
    wall(s, "grid"),
    s.gzipBytes.streets,
    s.gzipBytes.grid,
  ]),
);
for (const { scene, rate, samples } of rows) {
  const groups = Object.groupBy(samples, (s) => s.mode);
  console.log(key(scene), rate + "× CPU slowdown\n");
  table(
    [
      "Mode",
      "Frames",
      "Mean ms",
      "p95 ms",
      ">34 ms %",
      "Main ms/frame",
      "CPU ms/frame",
      "Build ms",
      "Start to 2 frames ms",
    ],
    Object.entries(groups).map(([mode, runs]) => {
      const frames = sorted(runs.flatMap((s) => s.frame));
      const perFrame = (k) =>
        round(mean(runs.map((s) => s[k] / s.frame.length)));
      return [
        mode,
        frames.length,
        round(mean(frames)),
        round(frames[Math.ceil(0.95 * frames.length) - 1]),
        round((100 * frames.filter((ms) => ms > 34).length) / frames.length),
        perFrame("mainMs"),
        perFrame("cpuMs"),
        round(median(runs.map(({ setup: s }) => s.json + s.paths + s.prepare))),
        round(median(runs.map((s) => s.setup.firstTwoFrames))),
      ];
    }),
  );
}
// Opt in only for fresh directories from SHOTS=1. Catch empty or shifted caches.
// Compare mean absolute RGB error to the error from removing all activity.
if (process.env.SHOTS && rows[0].samples.some((s) => s.mode === "cached"))
  for (const scene of scenes.values()) {
    const load = (mode) =>
      sharp(join(dir, [scene.name, scene.zoom, mode].join("-") + ".png"))
        .removeAlpha()
        .raw()
        .toBuffer();
    const orig = await load("streets");
    const error = async (mode) => {
      const other = await load(mode);
      assert.equal(other.length, orig.length);
      return (
        orig.reduce((total, val, i) => total + Math.abs(val - other[i]), 0) /
        orig.length
      );
    };
    const base = await error("base"),
      cached = await error("cached"),
      translate = await error("translate");
    console.log(key(scene), "RGB error against streets", {
      base: round(base),
      cached: round(cached),
      translate: round(translate),
    });
    assert(
      base > 0 && cached < base && translate < base,
      "Cache must preserve the activity layer",
    );
  }
