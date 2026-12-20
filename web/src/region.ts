import {
  BUFFALO,
  colors,
  DC,
  BOULDER,
  DENVER,
  SPRINGS,
  MONTGOMERY,
  NYC,
  places,
  SYR,
  type Point,
  type windowAt,
} from "./risk.ts";

export const gridZoom = 10;
export const streetZoom = 14;
export const blockZoom = 16.25;
export const mapPadding = 96;
const rad = Math.PI / 180;

// Match MapLibre's Web Mercator projection for the canvas, pins and hit tests.
export const north = (lat: number) => Math.asinh(Math.tan(lat * rad)) / rad;
export const latitude = (y: number) => Math.atan(Math.sinh(y * rad)) / rad;
export const scaleAt = (zoom: number) => (512 * 2 ** zoom) / 360;

export type Bounds = {
  west: number;
  south: number;
  east: number;
  north: number;
};

// Round outwards at the same precision as nearby searches. A little extra
// coverage keeps small pans and resizes within the last response.
export function viewBounds(
  [lng, lat]: Point,
  zoom: number,
  width: number,
  height: number,
  padding = 0,
): Bounds {
  const dx = (width / 2 + padding) / scaleAt(zoom);
  const dy = (height / 2 + padding) / scaleAt(zoom);
  const cy = north(lat);
  return {
    west: Math.floor((lng - dx) * 1000) / 1000,
    south: Math.floor(latitude(cy - dy) * 1000) / 1000,
    east: Math.ceil((lng + dx) * 1000) / 1000,
    north: Math.ceil(latitude(cy + dy) * 1000) / 1000,
  };
}

export function contains(outer: Bounds, inner: Bounds) {
  return (
    outer.west <= inner.west &&
    outer.east >= inner.east &&
    outer.south <= inner.south &&
    outer.north >= inner.north
  );
}

// A single backing surface includes the pan margin. Limit memory use on
// large, high-DPI displays to about 20 MB of RGBA pixels.
export function canvasRatio(width: number, height: number, dpr: number) {
  return Math.min(
    2,
    dpr,
    Math.sqrt(5_000_000 / (width * height)),
    8192 / Math.max(width, height),
  );
}

export function panOffset(from: Point, to: Point, zoom: number) {
  const scale = scaleAt(zoom);
  const dx = (from[0] - to[0]) * scale;
  const dy = (north(to[1]) - north(from[1])) * scale;
  if (Math.max(Math.abs(dx), Math.abs(dy)) <= mapPadding)
    return [dx, dy] as Point;
}

// Each request stays below the API's 0.08 degree span in both directions.
export function splitView(bounds: Bounds) {
  const parts: Bounds[] = [];
  for (let west = bounds.west; west < bounds.east;) {
    const east = Math.min(bounds.east, +(west + 0.06).toFixed(3));
    for (let south = bounds.south; south < bounds.north;) {
      const north = Math.min(bounds.north, +(south + 0.06).toFixed(3));
      parts.push({ west, south, east, north });
      south = north;
    }
    west = east;
  }
  return parts;
}

export function overview(width: number, height: number) {
  const cities = Object.values(places).map(({ point }) => point);
  const west = Math.min(...cities.map(([x]) => x));
  const east = Math.max(...cities.map(([x]) => x));
  const south = Math.min(...cities.map(([, y]) => north(y)));
  const top = Math.max(...cities.map(([, y]) => north(y)));

  // Keep the pins clear of the city picker, navigation rail and profile.
  const landscape = height <= 470;
  const left = width < 730 ? 80 : 150;
  const right = width < 730 && height < 830 ? 141 : 90;
  const bottom = landscape ? 120 : 285;
  const paddingTop = landscape ? 70 : 110;
  const scale = Math.min(
    Math.max(2, (width - left - right) / (east - west)),
    Math.max(22, (height - bottom - paddingTop) / (top - south)),
  );
  const center: Point = [
    (west + east) / 2 + (right - left) / (2 * scale),
    latitude(
      (top + south) / 2 - Math.min(10, (bottom - paddingTop) / (2 * scale)),
    ),
  ];
  return {
    center,
    zoom: Math.log2(scale / scaleAt(0)),
  };
}

// Include a city even when only the edge of its street grid is on screen.
const coverage: Record<string, Bounds> = {
  [BOULDER]: { west: -105.302, east: -105.178, south: 39.956, north: 40.095 },
  [SPRINGS]: { west: -104.924, east: -104.581, south: 38.715, north: 39.036 },
  [DENVER]: { west: -105.12, east: -104.59, south: 39.6, north: 39.9 },
  [SYR]: { west: -76.22, east: -76.06, south: 42.97, north: 43.1 },
  [BUFFALO]: { west: -78.93, east: -78.78, south: 42.81, north: 42.98 },
  // Check downtown Bethesda first because the DC bounding box overlaps it.
  [MONTGOMERY]: { west: -77.103, east: -77.085, south: 38.975, north: 38.995 },
  [DC]: { west: -77.13, east: -76.89, south: 38.8, north: 39.01 },
  [NYC]: { west: -74.27, east: -73.69, south: 40.48, north: 40.93 },
};

// Known points on the street grids. A county tile center can be in
// another jurisdiction or too far from the nearest named road.
const centers: Record<string, Point> = {
  "us-md-annapolis": [-76.492, 38.978],
  "us-md-baltimore-city": [-76.612, 39.29],
  "us-md-frederick": [-77.41, 39.414],
  "us-md-greenbelt": [-76.879, 39.001],
  "us-md-howard-county": [-76.858, 39.214],
  "us-md-hyattsville": [-76.94, 38.955],
  "us-md-laurel": [-76.85, 39.105],
  "us-md-prince-georges-county": [-76.75, 38.815],
};

export function registerCoverage(
  code: string,
  name: string,
  parts: { bounds: number[] }[],
) {
  if (!parts.length || !/^us-[a-z]{2}-[a-z0-9-]+$/.test(code)) return;
  if (!places[code]) {
    const [w, s, e, n] = parts[Math.floor(parts.length / 2)].bounds;
    places[code] = { name, point: centers[code] ?? [(w + e) / 2, (s + n) / 2] };
  }
  if (!coverage[code]) {
    coverage[code] = {
      west: Math.min(...parts.map((p) => p.bounds[0])),
      south: Math.min(...parts.map((p) => p.bounds[1])),
      east: Math.max(...parts.map((p) => p.bounds[2])),
      north: Math.max(...parts.map((p) => p.bounds[3])),
    };
  }
}

export function cityAt([lng, lat]: Point) {
  return Object.keys(coverage).find((code) =>
    contains(coverage[code], { west: lng, east: lng, south: lat, north: lat }),
  );
}

export function cityView(code: string, view: Bounds) {
  const b = coverage[code];
  if (!b) return;
  const west = Math.max(b.west, view.west);
  const east = Math.min(b.east, view.east);
  const south = Math.max(b.south, view.south);
  const north = Math.min(b.north, view.north);
  if (west < east && south < north) return { code, west, east, south, north };
}

type ActivityWindow = ReturnType<typeof windowAt>;
export type MapView = {
  visible: Bounds;
  padded: Bounds;
  window?: ActivityWindow;
};

export function sameWindow(a?: ActivityWindow, b?: ActivityWindow) {
  return a?.day === b?.day && a?.start === b?.start && a?.count === b?.count;
}

const strokes = ["unrated", "low", "moderate", "high", "weekday", "streets"] as const;
export const activityColors = [...colors, "#4783d6"];
export type ActivityPaths = Record<Exclude<(typeof strokes)[number], "streets">, string> & { streets?: string };

// Keep most of the previous rectangle during same-scale pans. A zoom, new
// time window, or long jump gets a fresh set of paths. Periodically rebuild
// even on short pans so offscreen geometry can't accumulate indefinitely.
export function activityUpdate(
  bounds: Bounds,
  window: ActivityWindow,
  previous?: ActivityLayer,
) {
  const fresh = { areas: [bounds], reuse: undefined };
  if (
    !previous ||
    previous.extensions >= 3 ||
    !sameWindow(previous.window, window)
  )
    return fresh;
  const old = previous.bounds;
  const { west, east, south, north } = bounds;
  const left = Math.max(west, old.west),
    right = Math.min(east, old.east);
  const bottom = Math.max(south, old.south),
    top = Math.min(north, old.north);
  if (
    Math.abs(east - west - (old.east - old.west)) > 0.00101 ||
    Math.abs(north - south - (old.north - old.south)) > 0.00201 ||
    left >= right ||
    bottom >= top ||
    (right - left) * (top - bottom) < ((east - west) * (north - south)) / 2
  )
    return fresh;
  const areas: Bounds[] = [];
  if (west < left) areas.push({ ...bounds, east: left });
  if (right < east) areas.push({ ...bounds, west: right });
  if (south < bottom)
    areas.push({ west: left, east: right, south, north: bottom });
  if (top < north) areas.push({ west: left, east: right, south: top, north });
  return { areas, reuse: previous };
}

export class ActivityLayer {
  readonly paths: Path2D[];
  readonly bounds: Bounds;
  readonly window: ActivityWindow;
  readonly extensions: number;
  private readonly geometrySize: number;
  // The encoded length estimates drawing cost without walking every point.
  // In the NYC seed, 200 kB represents roughly 4,000 blocks.
  get empty() {
    return this.geometrySize === 0;
  }
  get dense() {
    return this.geometrySize > 200_000;
  }
  constructor(
    bounds: Bounds,
    window: ActivityWindow,
    results: ActivityPaths[],
    previous?: ActivityLayer,
  ) {
    this.bounds = bounds;
    this.window = window;
    this.extensions = previous ? previous.extensions + 1 : 0;
    let size = previous?.geometrySize ?? 0;
    this.paths = strokes.map((level, i) => {
      const svg = results.map((r) => r[level]).join("");
      size += svg.length;
      const path = new Path2D(svg);
      if (previous) path.addPath(previous.paths[i]);
      return path;
    });
    this.geometrySize = size;
  }
  draw(
    g: CanvasRenderingContext2D,
    center: Point,
    zoom: number,
    dark: boolean,
    vectorReady = false,
  ) {
    // The overview API returns Web Mercator meters with Y increasing south.
    const scale = scaleAt(zoom);
    const px = scale / (6378137 * rad);
    // Keep dense strokes below one pixel to avoid costly wide round joins.
    const limit = this.dense ? 0.95 : Infinity;
    g.save();
    g.translate(
      g.canvas.clientWidth / 2 - center[0] * scale,
      g.canvas.clientHeight / 2 + north(center[1]) * scale,
    );
    g.scale(px, px);
    g.lineJoin = g.lineCap = "round";
    g.globalAlpha = vectorReady ? 0.95 : 0.85;
    this.paths.forEach((path, i) => {
      // The vector basemap already supplies the unrated street grid.
      if (vectorReady && i === 0) return;
      g.strokeStyle = strokes[i] === "streets" ? "#92969c"
        : i ? activityColors[i - 1] : dark ? "#545e6b" : "#cfcbbf";
      g.lineWidth =
        Math.min(limit, activityWidth(zoom, vectorReady) * (i ? 1 : 0.7)) / px;
      g.stroke(path);
    });
    g.restore();
  }
}

export const activityWidth = (zoom: number, vectorReady = false) =>
  zoom < streetZoom
    ? Math.max(0.65, (vectorReady ? 2 : 1.45) * 2 ** ((zoom - 13) / 2))
    : Math.max(vectorReady ? 3 : 2, Math.min(5, 3.8 * 2 ** (zoom - 16)));

// At the widest scale always frame all cities, even after zooming
// out around an off-center cursor. Allow panning again as we zoom in.
export function constrain(
  p: Point,
  zoom: number,
  fit: ReturnType<typeof overview>,
) {
  zoom = Math.max(fit.zoom, Math.min(19, zoom));
  const progress = Math.min(1, zoom - fit.zoom);
  const lng = Object.values(places).map(({ point }) => point[0]);
  const radius = progress * ((Math.max(...lng) - Math.min(...lng)) / 2 + 3);
  const clamp = (value: number, center: number) =>
    Math.min(center + radius, Math.max(center - radius, value));
  const center: Point = [
    clamp(p[0], fit.center[0]),
    Math.max(32, Math.min(49, clamp(p[1], fit.center[1]))),
  ];
  return { center, zoom };
}

type Layer =
  | "land"
  | "lake"
  | "urban"
  | "river"
  | "border"
  | "road"
  | "highway"
  | "street";
type Town = [number, string, number, number];

export class Region {
  paths: Record<Layer, Path2D>;
  towns: Town[];
  constructor(data: { paths: Record<Layer, string>; towns: Town[] }) {
    this.paths = Object.fromEntries(
      Object.entries(data.paths).map(([layer, path]) => [
        layer,
        new Path2D(path),
      ]),
    ) as Record<Layer, Path2D>;
    this.towns = data.towns;
  }

  draw(
    g: CanvasRenderingContext2D,
    x: (lng: number) => number,
    y: (lat: number) => number,
    zoom: number,
    dark: boolean,
    showGrid: boolean,
  ) {
    const px = scaleAt(zoom) / 1000;
    const water = dark ? "#153448" : "#addafa";
    const land = dark ? "#242b32" : "#f3f2e9";
    const paths = this.paths;
    g.save();
    g.fillStyle = water;
    g.fillRect(0, 0, g.canvas.clientWidth, g.canvas.clientHeight);
    g.translate(x(-76), y(41));
    g.scale(px, px);
    g.fillStyle = land;
    g.fill(paths.land, "evenodd");
    g.globalAlpha = Math.max(0, Math.min(1, 11 - zoom));
    g.fillStyle = dark ? "#353d47" : "#e4e1d9";
    if (g.globalAlpha) g.fill(paths.urban, "evenodd");
    g.globalAlpha = 1;
    g.fillStyle = water;
    g.fill(paths.lake, "evenodd");
    function stroke(layer: Layer, color: string, width: number) {
      g.strokeStyle = color;
      g.lineWidth = width / px;
      g.stroke(paths[layer]);
    }
    stroke("river", dark ? "#28506a" : "#98caec", 1.3);
    stroke("road", dark ? "#39414a" : "#dfdccf", Math.min(1.5, zoom / 10));
    stroke("highway", dark ? "#585f69" : "#fff", 1.9);
    if (zoom < 10) g.setLineDash([5 / px, 3 / px]);
    stroke("border", dark ? "#868797" : "#9a999f", 1.15);
    g.restore();
    if (showGrid && zoom >= gridZoom) this.drawStreets(g, x, y, zoom, dark);
  }

  drawStreets(
    g: CanvasRenderingContext2D,
    x: (lng: number) => number,
    y: (lat: number) => number,
    zoom: number,
    dark: boolean,
  ) {
    const px = scaleAt(zoom) / 10000;
    g.save();
    g.translate(x(-76), y(41));
    g.scale(px, px);
    g.strokeStyle = dark ? "#545e6b" : "#cfcbbf";
    g.lineWidth = Math.min(5, Math.max(0.4, 15 * 2 ** (zoom - 16))) / px;
    g.stroke(this.paths.street);
    g.restore();
  }
}
