export type Point = [number, number];
export interface RawBlock {
  block: number;
  lines: number[][];
  from: string;
  to: string;
  key?: string;
  weekdays?: number[];
  sweeping?: string;
  slots?: [number, number][];
  windows?: string;
  volume?: [number, number][];
  tickets?: number;
  fine?: number | null;
  cats?: [number, number][];
}
export interface Snapshot {
  insights?: {
    grid: number[];
    ranking: { name: string; n: number }[][];
    categories: Record<string, number>;
  };
  version?: number;
  city: string;
  timeZone: string;
  weeks: number;
  coverageStart: string;
  coverageEnd: string;
  attribution: string;
  citywide?: { year: number; categories: Record<string, number> };
  categories: string[];
  streets: { name: string; blocks: RawBlock[] }[];
}
export interface AreaResult {
  code: string | null;
  revision: string | null;
  snapshot: Snapshot | null;
  truncated: boolean;
}
export interface Block extends RawBlock {
  name: string;
  id: string;
  center: Point;
  masks: Map<number, bigint>;
  runs?: string;
  bounds: number[];
  detail: string;
}
export const SYR = "us-ny-syracuse",
  BOULDER = "us-co-boulder",
  SPRINGS = "us-co-colorado-springs",
  DENVER = "us-co-denver",
  BUFFALO = "us-ny-buffalo",
  MONTGOMERY = "us-md-montgomery-county",
  DC = "us-dc-washington",
  NYC = "us-ny-new-york-city";
export const places: Record<string, { name: string; point: Point }> = {
  [SYR]: { name: "Syracuse", point: [-76.13555, 43.0416] },
  [BUFFALO]: { name: "Buffalo", point: [-78.874, 42.89] },
  [MONTGOMERY]: { name: "Bethesda, MD", point: [-77.097, 38.988] },
  [DC]: { name: "Washington, DC", point: [-77.026, 38.898] },
  [NYC]: { name: "New York City", point: [-73.986, 40.754] },
  [DENVER]: { name: "Denver, CO", point: [-104.99, 39.74] },
  [BOULDER]: { name: "Boulder, CO", point: [-105.279, 40.017] },
  [SPRINGS]: { name: "Colorado Springs, CO", point: [-104.823, 38.834] },
};
export const hr = 3600000,
  days = [
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
    "Sunday",
  ];
export const durations = [1, 2, 4, 8, 12];
export const levels = ["Low", "Moderate", "High"];
export const colors = ["#29c285", "#ffa31a", "#ff4554"];
export function hour(h: number) {
  return (h % 12 || 12) + (h % 24 < 12 ? " AM" : " PM");
}
export function clock(t: number, zone = "America/New_York") {
  return new Date(t).toLocaleTimeString("en-US", {
    timeZone: zone,
    hour: "numeric",
    minute: "2-digit",
  });
}
export function money(c?: number | null) {
  return c == null
    ? "Unavailable"
    : (c / 100).toLocaleString("en-US", { style: "currency", currency: "USD" });
}
const clocks = new Map<string, Intl.DateTimeFormat>();
export function parts(t: number, zone: string) {
  if (!clocks.has(zone))
    clocks.set(
      zone,
      new Intl.DateTimeFormat("en-US", {
        timeZone: zone,
        weekday: "long",
        hourCycle: "h23",
        hour: "numeric",
        minute: "numeric",
      }),
    );
  const pieces = Object.fromEntries(
    clocks
      .get(zone)!
      .formatToParts(t)
      .map((p) => [p.type, p.value]),
  );
  return {
    day: days.indexOf(pieces.weekday),
    hour: +pieces.hour,
    minute: +pieces.minute,
  };
}
export function windowAt(t: number, zone: string, hours?: number) {
  const p = parts(t, zone);
  const first = p.hour + Number(!!hours && p.minute > 45);
  return {
    day: (p.day + Math.floor(first / 24)) % 7,
    start: first % 24,
    count: hours ? hours + Number(p.minute >= 15 && p.minute <= 45) : 1,
  };
}
export function windowByte(runs: string, index: number) {
  if (index < 0 || index >= 4200) throw Error("Invalid parking window");
  for (let i = 0; i + 1 < runs.length; i += 2) {
    index -= runs.charCodeAt(i);
    if (index < 0) return runs.charCodeAt(i + 1);
  }
  throw Error("Incomplete activity table");
}
export function countBits(x: bigint) {
  let n = 0;
  while (x > 0n) {
    n++;
    x &= x - 1n;
  }
  return n;
}
export function level(f: number) {
  return f >= 0.6 ? 2 : f >= 0.25 ? 1 : 0;
}
export function distance(p: Point, q: Point) {
  return (
    Math.hypot((p[0] - q[0]) * Math.cos((p[1] * Math.PI) / 180), p[1] - q[1]) *
    111195
  );
}
export function nearest(p: Point, blocks: Block[], radius = 250) {
  const sx = 111195 * Math.cos((p[1] * Math.PI) / 180),
    sy = 111195;
  const hits: { b: Block; d: number }[] = [];
  for (const b of blocks) {
    const [w, s, e, n] = b.bounds;
    if (
      p[0] < w - radius / sx ||
      p[0] > e + radius / sx ||
      p[1] < s - radius / sy ||
      p[1] > n + radius / sy
    )
      continue;
    let d = Infinity;
    for (const line of b.lines)
      for (let i = 2; i < line.length; i += 2) {
        const x = (line[i - 2] - p[0]) * sx,
          y = (line[i - 1] - p[1]) * sy,
          dx = (line[i] - line[i - 2]) * sx,
          dy = (line[i + 1] - line[i - 1]) * sy;
        const f = Math.max(
          0,
          Math.min(1, -(x * dx + y * dy) / (dx * dx + dy * dy || 1)),
        );
        d = Math.min(d, Math.hypot(x + dx * f, y + dy * f));
      }
    if (d <= radius) hits.push({ b, d });
  }
  return hits.sort((a, b) => a.d - b.d);
}
export function match(p: Point, accuracy: number, blocks: Block[]) {
  const hits = nearest(
    p,
    blocks,
    accuracy <= 60 ? 75 : Math.min(200, accuracy * 1.5),
  );
  return {
    hits,
    confident:
      accuracy >= 0 &&
      accuracy <= 60 &&
      hits.length > 0 &&
      (hits.length === 1 || hits[1].d - hits[0].d > Math.max(12, accuracy / 2)),
  };
}
export class City {
  citywide?: { total: number; year: number; top: [string, number][] };
  blocks: Block[] = [];
  streets = new Map<string, Block[]>();
  data: Snapshot;
  code: string;
  endDay: number;
  mask: bigint;
  get streetsOnly() {
    return this.data.version === 4;
  }
  constructor(data: Snapshot, code = SYR) {
    this.data = data;
    this.code = code;
    if (data.citywide) {
      const rows = Object.entries(data.citywide.categories);
      this.citywide = {
        year: data.citywide.year,
        total: rows.reduce((sum, [, count]) => sum + count, 0),
        top: rows.sort((a, b) => b[1] - a[1]).slice(0, 3),
      };
    }
    this.endDay = (new Date(data.coverageEnd).getUTCDay() + 6) % 7;
    this.mask = (1n << BigInt(data.weeks)) - 1n;
    for (const { name, blocks } of data.streets) {
      const street = blocks.map((b) => {
        const a = b.lines.flat(),
          xs = a.filter((_, i) => i % 2 === 0),
          ys = a.filter((_, i) => i % 2 === 1);
        const w = Math.min(...xs),
          e = Math.max(...xs),
          s = Math.min(...ys),
          n = Math.max(...ys);
        const center: Point = [(w + e) / 2, (s + n) / 2];
        return {
          ...b,
          name,
          center,
          bounds: [w, s, e, n],
          id: b.key || name + "|" + b.block,
          runs: b.windows ? atob(b.windows) : undefined,
          masks: new Map((b.slots || []).map(([k, m]) => [k, BigInt(m)])),
          detail: [
            b.block ? b.block + " block" : "",
            [b.from, b.to].filter(Boolean).join(" to "),
          ]
            .filter(Boolean)
            .join(" · "),
        };
      });
      this.streets.set(name, street);
      this.blocks.push(...street);
    }
  }
  // Start from the original nearby result each time, so panning doesn't
  // accumulate the whole city. Blocks crossing adjacent areas share a key.
  withViewport(snapshots: Snapshot[], keep: (Block | undefined)[]) {
    const blocks = new Map(this.blocks.map((b) => [b.id, b]));
    for (const b of keep) if (b) blocks.set(b.id, b);
    for (const data of snapshots)
      for (const b of new City(data, this.code).blocks)
        if (!blocks.has(b.id)) blocks.set(b.id, b);
    const city = new City({ ...this.data, streets: [] }, this.code);
    city.blocks = [...blocks.values()];
    for (const b of city.blocks) {
      const street = city.streets.get(b.name);
      if (street) street.push(b);
      else city.streets.set(b.name, [b]);
    }
    for (const [name, blocks] of city.streets) {
      blocks.sort((a, b) => a.block - b.block);
      city.data.streets.push({ name, blocks });
    }
    return city;
  }
  rate(b: Block, day: number, start: number, count = 1) {
    if (!b.tickets || this.data.weeks < 4) return null;
    if (b.runs) {
      const value = windowByte(b.runs, (day * 24 + start) * 25 + count - 1);
      const n = value & 63,
        fraction = n / this.data.weeks;
      return {
        n,
        fraction,
        percent: Math.round(100 * fraction),
        level: value >>> 6,
      };
    }
    let bits = 0n;
    for (let i = start; i < start + count; i++) {
      const delta = Math.floor(i / 24),
        later = (day + delta) % 7;
      const shift =
        (((this.endDay - later + 7) % 7) -
          ((this.endDay - day + 7) % 7) +
          delta) /
        7;
      bits |= (b.masks.get(later * 24 + (i % 24)) || 0n) << BigInt(shift);
    }
    const n = countBits(bits & this.mask),
      fraction = n / this.data.weeks;
    return {
      n,
      fraction,
      percent: Math.round(100 * fraction),
      level: level(fraction),
    };
  }
  activity(b: Block, time: number, hours?: number) {
    const w = windowAt(time, this.data.timeZone, hours);
    return this.rate(b, w.day, w.start, w.count);
  }
  better(b: Block, t: number, h: number) {
    const original = this.activity(b, t, h);
    if (!original) return;
    let best = original.fraction,
      when = 0;
    const base = t - parts(t, this.data.timeZone).minute * 60000;
    for (let i = 1; i <= 8; i++) {
      const time = base + i * hr,
        r = this.activity(b, time, h)!;
      if (r.fraction < best) {
        best = r.fraction;
        when = time;
      }
    }
    return original.fraction - best >= 0.1
      ? { when, percent: Math.round(best * 100) }
      : undefined;
  }
  rise(b: Block, t: number, end: number) {
    const prev = this.activity(b, t);
    if (!prev) return;
    for (
      let next = Math.floor(t / hr) * hr + hr;
      next + 900000 <= end;
      next += hr
    ) {
      if ((this.activity(b, next)?.level ?? 0) > prev.level) return next;
    }
    return;
  }
  insight(slot: number) {
    if (this.data.insights) return this.data.insights.ranking[slot] || [];
    return [...this.streets]
      .map(([name, blocks]) => ({
        name,
        n: countBits(
          blocks.reduce((m, b) => m | (b.masks.get(slot) || 0n), 0n),
        ),
      }))
      .filter((x) => x.n)
      .sort((a, b) => b.n - a.n || a.name.localeCompare(b.name))
      .slice(0, 5);
  }
  totals() {
    if (this.data.insights) {
      const { grid, categories } = this.data.insights;
      return {
        grid,
        peak: Math.max(...grid, 1),
        cats: Object.entries(categories)
          .map(([name, n]) => ({ name, n }))
          .filter((x) => x.n)
          .sort((a, b) => b.n - a.n),
      };
    }
    const grid = Array(168).fill(0) as number[],
      cats = this.data.categories.map((name) => ({ name, n: 0 }));
    for (const b of this.blocks) {
      for (const [i, m] of b.masks) grid[i] += countBits(m);
      for (const [i, n] of b.cats || []) cats[i].n += n;
    }
    return {
      grid,
      peak: Math.max(...grid, 1),
      cats: cats.sort((a, b) => b.n - a.n).filter((x) => x.n),
    };
  }
}
export function locateTicket(city: City, address: string) {
  const normalize = (s: string) =>
    s
      .toUpperCase()
      .replace(
        /\b(STREET|ST|AVENUE|AVE|ROAD|RD|DRIVE|DR|BLVD|BOULEVARD|PL|PLACE|BLOCK|OF|BLK)\b/g,
        "",
      )
      .replace(/[^A-Z0-9 ]/g, "")
      .trim()
      .replace(/\s+/g, " ");
  const [street, cross] = address.split(/\s*(?:&|\/|@|\bAT\b|\bAND\b)\s*/i);
  const key = normalize(street.replace(/^\s*\d+\s+/, ""));
  const names = [...city.streets.keys()].filter((n) => normalize(n) === key);
  if (!key || names.length !== 1) return;
  let blocks = city.streets.get(names[0])!;
  const number = street.match(/^\s*(\d+)\s+/);
  if (number)
    blocks = blocks.filter(
      (b) => b.block === Math.floor(+number[1] / 100) * 100,
    );
  if (cross) {
    const corner = normalize(cross);
    const other = city.blocks.filter((b) => normalize(b.name) === corner);
    for (const b of blocks)
      for (const line of b.lines)
        for (const pair of [line.slice(0, 2), line.slice(-2)]) {
          const pin = pair as Point;
          if (nearest(pin, other, 12).length) return { blocks: [b], pin };
        }
    return;
  }
  if (blocks.length) return { blocks, pin: null };
  return;
}
