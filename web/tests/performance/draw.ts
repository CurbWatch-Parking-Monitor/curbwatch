// Browser-only replay. Use the production drawing code without network or input jitter.
import "@angular/compiler";
import { Injector, NgZone, runInInjectionContext } from "@angular/core";
import { StreetMap } from "../../src/map";
import {
  ActivityLayer,
  Region,
  gridZoom,
  north,
  scaleAt,
  streetZoom,
  viewBounds,
} from "../../src/region.ts";
import { City, places, windowAt, type Point } from "../../src/risk.ts";

const canvas = document.querySelector("canvas")!;
const injector = Injector.create({
  providers: [{ provide: NgZone, useValue: { run: (fn: () => void) => fn() } }],
});
const map = runInInjectionContext(injector, () => new StreetMap());
const minute = Date.parse("2026-12-08T10:00:00-05:00") / 60000;
const win = windowAt(minute * 60000, "America/New_York", 2);
const frame = () =>
  new Promise<number>((resolve) => requestAnimationFrame(resolve));
let center: Point, streets: string, cells: string, step: number;
let buffer: HTMLCanvasElement | undefined;
let translate: boolean;

export function load(
  data: {
    center: Point;
    zoom: number;
    step: number;
    streets: string;
    grid: string;
  },
  region: ConstructorParameters<typeof Region>[0],
) {
  center = data.center;
  streets = data.streets;
  cells = data.grid;
  step = data.step;
  map.surface = { nativeElement: canvas };
  map.region = new Region(region);
  // The NYC overview does not read individual Syracuse blocks.
  map.city = map.offline = new City({
    city: "Syracuse",
    timeZone: "America/New_York",
    weeks: 4,
    coverageStart: "2026-11-09",
    coverageEnd: "2026-12-06",
    attribution: "",
    categories: [],
    streets: [],
  });
  map.cities = Object.entries(places);
  map.minute = minute;
  map.zoom = data.zoom;
  map.dark = true;
  map.allowRequests = false;
}

function cached(layer: ActivityLayer) {
  // Cache the padded extent at one device pixel per CSS pixel for this zoom only.
  const tile = (buffer = document.createElement("canvas"));
  tile.width = innerWidth + 192;
  tile.height = innerHeight + 192;
  tile.style.cssText = "position:fixed;visibility:hidden";
  document.body.append(tile);
  if (tile.clientWidth !== tile.width || tile.clientHeight !== tile.height)
    throw new Error("Cached map needs 96px of padding on every side");
  layer.draw(tile.getContext("2d")!, center, map.zoom, true);
  return (g: CanvasRenderingContext2D, p: Point, zoom: number) => {
    const scale = scaleAt(zoom);
    g.drawImage(
      tile,
      Math.round((center[0] - p[0]) * scale) - 96,
      Math.round((north(p[1]) - north(center[1])) * scale) - 96,
    );
  };
}

function grouped(data: number[][], markHigh: boolean) {
  const xs = data.map((c) => c[0]),
    ys = data.map((c) => c[1]);
  const x = Math.min(...xs),
    y = Math.max(...ys);
  const tile = document.createElement("canvas");
  tile.width = Math.max(...xs) - x + 1;
  tile.height = y - Math.min(...ys) + 1;
  const g = tile.getContext("2d")!;
  const hotspots = data.filter((c) => c[5] > 0);
  // Show the mix of rated blocks. No data stays transparent.
  for (const [i, j, , low, moderate, high] of data) {
    const count = low + moderate + high;
    if (!count) continue;
    const r = (41 * low + 255 * (moderate + high)) / count;
    const green = (194 * low + 163 * moderate + 69 * high) / count;
    const b = (133 * low + 26 * moderate + 84 * high) / count;
    g.fillStyle = `rgba(${r},${green},${b},${markHigh ? 0.48 : 0.75})`;
    g.fillRect(i - x, y - j, 1, 1);
  }
  return (g: CanvasRenderingContext2D, p: Point, zoom: number) => {
    const scale = scaleAt(zoom),
      size = (step * scale) / ((6378137 * Math.PI) / 180);
    const left = innerWidth / 2 - p[0] * scale + x * size,
      top = innerHeight / 2 + north(p[1]) * scale - (y + 1) * size;
    g.drawImage(tile, left, top, tile.width * size, tile.height * size);
    if (!markHigh) return;
    // Mark cells containing high activity even if the average is low.
    // The symbol belongs to the area, not an individual parking location.
    g.save();
    g.beginPath();
    for (const [i, j] of hotspots) {
      const cx = left + (i - x + 0.5) * size,
        cy = top + (y - j + 0.5) * size;
      g.moveTo(cx + 4, cy);
      g.arc(cx, cy, 4, 0, 2 * Math.PI);
    }
    g.lineWidth = 1.5;
    g.strokeStyle = "#242932";
    g.fillStyle = "#ff4554";
    g.fill();
    g.stroke();
    g.restore();
  };
}

// Reproduce the original wide strokes and device resolution for comparison.
class UncappedLayer extends ActivityLayer {
  override get dense() {
    return false;
  }
}

function flatEnds(layer: ActivityLayer) {
  const draw = layer.draw.bind(layer);
  layer.draw = (g, ...args) => {
    const stroke = g.stroke.bind(g);
    g.stroke = (path?: Path2D) => {
      g.lineCap = "butt";
      g.lineJoin = "bevel";
      if (path) stroke(path);
      else stroke();
    };
    try {
      draw(g, ...args);
    } finally {
      Reflect.deleteProperty(g, "stroke");
    }
  };
}

export async function prepare(mode: string) {
  map.activity = undefined;
  buffer?.remove();
  buffer = undefined;
  map.center = center;
  translate = mode === "translate";
  // Upper bound for compositor-only panning. DOM pins would move separately.
  canvas.style.cssText = translate
    ? "width:calc(100vw + 192px);height:calc(100vh + 192px);transform:translate3d(-96px,-96px,0);will-change:transform"
    : "";
  canvas.style.filter = mode === "blur" ? "blur(3px)" : "";
  const bounds = viewBounds(center, map.zoom, innerWidth, innerHeight, 96);
  await frame();
  const start = performance.now();
  const areas = mode === "grid" || mode === "hotspots";
  const data = mode === "base" ? null : JSON.parse(areas ? cells : streets);
  const parsed = performance.now();
  const Layer =
    mode === "uncapped" || mode === "flat" ? UncappedLayer : ActivityLayer;
  const layer = new Layer(bounds, win, mode === "base" || areas ? [] : [data]);
  const vectors = performance.now();
  if (mode === "base") layer.draw = () => {};
  if (mode === "cached") layer.draw = cached(layer);
  if (areas) layer.draw = grouped(data, mode === "hotspots");
  if (mode === "flat") flatEnds(layer);
  map.activity = layer;
  if (map.zoom < gridZoom || map.zoom >= streetZoom || map.hours !== 2)
    throw new Error("Replay requires a two-hour city overview");
  const ready = performance.now();
  map.draw();
  const submitted = performance.now();
  await frame();
  await frame();
  return {
    json: parsed - start,
    paths: vectors - parsed,
    prepare: ready - vectors,
    firstSubmit: submitted - ready,
    firstTwoFrames: performance.now() - start,
  };
}

export async function pan(count: number) {
  const times: number[] = [],
    submit: number[] = [];
  // Under the API's 96px overscan. All variants draw identical camera positions.
  for (let i = 0; i <= count; i++) {
    await frame();
    const now = performance.now();
    times.push(now);
    if (i === count) break;
    const dx = 72 * Math.sin((2 * Math.PI * i) / count);
    map.center = [center[0] + dx / scaleAt(map.zoom), center[1]];
    if (translate)
      canvas.style.transform = `translate3d(${-96 - dx}px,-96px,0)`;
    else map.draw();
    submit.push(performance.now() - now);
  }
  return { frame: times.slice(1).map((v, i) => v - times[i]), submit };
}
