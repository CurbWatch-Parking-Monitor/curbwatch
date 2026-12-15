import { BUFFALO, DC, MONTGOMERY, NYC, places, SYR, type Point } from "./risk.ts";

export const streetZoom = 14;
export const blockZoom = 16.25;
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

const cities = Object.values(places).map(({ point }) => point);
const west = Math.min(...cities.map(([x]) => x));
const east = Math.max(...cities.map(([x]) => x));
const south = Math.min(...cities.map(([, y]) => north(y)));
const top = Math.max(...cities.map(([, y]) => north(y)));

export function overview(width: number, height: number) {
  // Keep the pins clear of the city picker, navigation rail and profile.
  const landscape = height <= 470;
  const left = width < 730 ? 80 : 150;
  const right = width < 730 && height < 830 ? 141 : 90;
  const bottom = landscape ? 95 : 285;
  const paddingTop = landscape ? 70 : 110;
  const scale = Math.min(
    Math.max(20, (width - left - right) / (east - west)),
    Math.max(22, (height - bottom - paddingTop) / (top - south)),
  );
  const center: Point = [
    (west + east) / 2 + (right - left) / (2 * scale),
    latitude((top + south) / 2 - (bottom - paddingTop) / (2 * scale)),
  ];
  return { center, zoom: Math.log2(scale / scaleAt(0)) };
}

// Bounds of the street snapshots, with a margin for panning at their edges.
// The nearby endpoint remains authoritative for individual block coverage.
export function cityAt([lng, lat]: Point) {
  if (lng >= -76.22 && lng <= -76.06 && lat >= 42.97 && lat <= 43.1) return SYR;
  // Downtown Bethesda overlaps the broader DC bounds.
  if (lng >= -77.103 && lng <= -77.085 && lat >= 38.975 && lat <= 38.995) return MONTGOMERY;
  if (lng >= -78.93 && lng <= -78.78 && lat >= 42.81 && lat <= 42.98)
    return BUFFALO;
  if (lng >= -77.13 && lng <= -76.89 && lat >= 38.8 && lat <= 39.01) return DC;
  if (lng >= -74.27 && lng <= -73.69 && lat >= 40.48 && lat <= 40.93)
    return NYC;
  return undefined;
}

// At the widest scale always frame all supported cities, even after zooming
// out around an off-center cursor. Allow panning again as we zoom in.
export function constrain(
  p: Point,
  zoom: number,
  fit: ReturnType<typeof overview>,
) {
  zoom = Math.max(fit.zoom, Math.min(19, zoom));
  const radius = Math.min(6, 5 * (zoom - fit.zoom));
  const clamp = (value: number, center: number) =>
    Math.min(center + radius, Math.max(center - radius, value));
  const center: Point = [
    clamp(p[0], fit.center[0]),
    clamp(p[1], fit.center[1]),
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
    if (zoom >= 10) this.drawStreets(g, x, y, zoom, dark);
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
