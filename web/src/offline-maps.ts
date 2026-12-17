import { openDB } from "idb";
import type { Store } from "./store";
import type { Bounds } from "./region.ts";
import type { Snapshot } from "./risk.ts";

interface Part {
  hash: string;
  size: number;
  length: number;
  streets: string[];
  bounds: number[];
}
interface Release {
  code: string;
  revision: string;
  header: Omit<Snapshot, "streets">;
  files: Part[];
}
type ContextIndex = Record<string, { hash: string; size: number }>;
interface Catalog {
  context?: ContextIndex;
  version: number;
  cities: Release[];
}
type Installed = Record<string, Release & { saved: number }>;
const encoder = new TextEncoder();
const decoder = new TextDecoder();
const hex = (b: ArrayBuffer) =>
  Array.from(new Uint8Array(b), (x) => x.toString(16).padStart(2, "0")).join(
    "",
  );
const day = 86400000;
const layers = ["region", "bethesda-context", "syracuse-context"];

// Only the verified browser session receives the key. A service worker never
// caches these requests. Files can be shared by tabs in the same session.
export class OfflineMaps {
  catalog: Release[] = [];
  private layers: ContextIndex = {};
  private savedLayers: ContextIndex = {};
  changed?: () => void;
  get contextSize() {
    return Object.values(this.layers).reduce((n, layer) => n + layer.size, 0);
  }
  get pendingLayers() {
    return Object.entries(this.layers).reduce(
      (n, [name, layer]) =>
        n + (this.savedLayers[name]?.hash === layer.hash ? 0 : layer.size),
      0,
    );
  }
  installed: Installed = {};
  busy = false;
  status = "";
  requested = false;
  checked = 0;
  available?: number;
  private tag = "";
  private attempt = 0;
  private readonly generation: number;
  private readonly owner: number;
  private key?: CryptoKey;
  private readonly db;
  private savedNames = new Map<string, string[]>();
  constructor(
    private store: Store,
    private signal: AbortSignal,
  ) {
    this.owner = store.user!.id;
    this.generation = store.generation;
    this.db = openDB("cw-offline-maps-" + this.owner, 1, {
      upgrade(db) {
        db.createObjectStore("files");
      },
    });
    this.db.catch(() => {});
    signal.addEventListener("abort", () => {
      this.key = undefined;
      void this.db.then((d) => d.close()).catch(() => {});
    });
  }
  get bytes() {
    return (
      this.contextSize +
      this.catalog.reduce(
        (n, c) => n + c.files.reduce((s, p) => s + p.size, 0),
        0,
      )
    );
  }
  get remaining() {
    const known = new Set(
      Object.values(this.installed).flatMap((c) => c.files.map((f) => f.hash)),
    );
    return (
      this.pendingLayers +
      this.catalog
        .flatMap((c) => c.files)
        .reduce(
          (total, part) => total + (known.has(part.hash) ? 0 : part.size),
          0,
        )
    );
  }
  format(n: number) {
    return (n / 1e6).toFixed(1) + " MB";
  }
  date(n: number) {
    return new Date(n).toLocaleString(undefined, {
      dateStyle: "medium",
      timeStyle: "short",
    });
  }
  private guard() {
    if (
      this.signal.aborted ||
      this.generation !== this.store.generation ||
      this.store.user?.id !== this.owner ||
      Date.now() >= this.store.expiresAt
    )
      throw Error("Session ended.");
  }
  private async get(path: string, tag = "") {
    this.guard();
    const r = await fetch("/api/v1/web/maps/" + path, {
      signal: AbortSignal.any([this.signal, AbortSignal.timeout(30000)]),
      cache: "no-store",
      redirect: "error",
      headers: {
        "X-CurbWatch-Owner": String(this.owner),
        ...(tag ? { "If-None-Match": tag } : {}),
      },
    });
    this.guard();
    if (r.status === 401 || r.status === 403) this.store.setUser();
    if (!r.ok && r.status !== 304) throw Error("Map download interrupted.");
    return r;
  }
  private async read(name: string) {
    this.guard();
    if (!this.key) return;
    const file = await (await this.db).get("files", name);
    if (!file) return;
    const plain = await crypto.subtle.decrypt(
      { name: "AES-GCM", iv: file.iv, additionalData: encoder.encode(name) },
      this.key,
      file.data,
    );
    const data = await new Response(
      new Blob([plain]).stream().pipeThrough(new DecompressionStream("gzip")),
    ).arrayBuffer();
    this.guard();
    return data;
  }
  private async save(name: string, raw: ArrayBuffer) {
    if (!this.key) throw Error("Offline storage unavailable.");
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const zipped = await new Response(
      new Blob([raw]).stream().pipeThrough(new CompressionStream("gzip")),
    ).arrayBuffer();
    const data = await crypto.subtle.encrypt(
      { name: "AES-GCM", iv, additionalData: encoder.encode(name) },
      this.key,
      zipped,
    );
    const db = await this.db;
    this.guard();
    await db.put("files", { iv, data }, name);
  }
  private async metadata() {
    const value = encoder.encode(
      JSON.stringify({
        installed: this.installed,
        layers: this.savedLayers,
        requested: this.requested,
        checked: this.checked,
      }),
    );
    await this.save("active", value.buffer);
  }
  async open() {
    try {
      if (this.store.mapKey.length === 64) {
        this.key = await crypto.subtle.importKey(
          "raw",
          Uint8Array.from(this.store.mapKey.match(/../g)!, (h) =>
            parseInt(h, 16),
          ),
          "AES-GCM",
          false,
          ["encrypt", "decrypt"],
        );
        const raw = await this.read("active");
        if (raw) {
          const state = JSON.parse(decoder.decode(raw));
          this.installed = state.installed;
          this.savedLayers = this.layers = state.layers || {};
          this.requested = state.requested;
          this.checked = state.checked;
          this.catalog = Object.values(this.installed);
        }
      }
    } catch {
      this.status = "Check for updates to refresh offline storage.";
    }
    if (!this.catalog.length) await this.catalogue();
    void navigator.storage
      ?.estimate()
      .then((v) => {
        if (v.quota) this.available = v.quota - (v.usage || 0);
      })
      .catch(() => {});
  }
  async reconnect() {
    if (this.requested || this.busy) return;
    await this.catalogue();
    this.changed?.();
  }
  private async catalogue() {
    const r = await this.get("catalog/", this.tag);
    if (r.status !== 304) {
      const data: Catalog = await r.json();
      if (data.version !== 1 || !data.cities.length)
        throw Error("Map update required.");
      for (const city of data.cities) {
        if (
          !city.files?.length ||
          !city.files.every(
            (p) =>
              p.bounds.length === 4 &&
              p.bounds.every(Number.isFinite) &&
              p.size > 0 &&
              p.length > 0 &&
              p.length <= 8388608 &&
              /^[a-f0-9]{64}$/.test(p.hash),
          )
        )
          throw Error("Invalid map release.");
      }
      this.layers = data.context || {};
      this.catalog = data.cities;
      this.tag = r.headers.get("ETag") || "";
    }
  }
  async context(name: string, refresh = false) {
    const expected =
      (refresh ? this.layers : this.savedLayers)[name] || this.layers[name];
    const key = "context-" + (expected?.hash || name);
    const local = await this.read(key).catch(() => undefined);
    if (local) return refresh ? undefined : JSON.parse(decoder.decode(local));
    const response = await this.get("context/" + name + "/");
    const raw = await response.arrayBuffer();
    if (
      expected &&
      (raw.byteLength !== expected.size ||
        hex(await crypto.subtle.digest("SHA-256", raw)) !== expected.hash)
    )
      throw Error("Incomplete map context.");
    const content = JSON.parse(decoder.decode(raw));
    if (refresh) await this.save(key, raw);
    return content;
  }
  async sync(first: string, manual = false) {
    if (
      this.busy ||
      (!manual &&
        (!this.requested ||
          !navigator.onLine ||
          Date.now() - this.checked < day / 4 ||
          Date.now() - this.attempt < 60000))
    )
      return;
    this.busy = true;
    this.attempt = Date.now();
    try {
      const run = async () => {
        await this.catalogue();
        const previous = await this.read("active").catch(() => undefined);
        if (previous)
          this.installed = JSON.parse(decoder.decode(previous)).installed;
        this.requested = true;
        await this.metadata();
        if (manual) void navigator.storage?.persist?.().catch(() => {});
        if (this.available !== undefined && this.remaining > this.available)
          throw new DOMException("Storage full", "QuotaExceededError");
        const db = await this.db;
        const known = new Set(await db.getAllKeys("files"));
        for (const city of [...this.catalog].sort(
          (a, b) => Number(b.code === first) - Number(a.code === first),
        )) {
          let done = 0;
          for (const part of city.files) {
            this.status =
              city.header.city + " · " + ++done + " / " + city.files.length;
            if (!manual && known.has(part.hash)) continue;
            let raw = await this.read(part.hash).catch(() => undefined);
            if (!raw) {
              raw = await this.requestPart(part);
              await this.save(part.hash, raw);
            }
          }
          this.guard();
          if (this.installed[city.code]?.revision === city.revision) continue;
          const old = this.installed;
          this.installed = {
            ...old,
            [city.code]: {
              ...city,
              saved:
                old[city.code]?.revision === city.revision
                  ? old[city.code].saved
                  : Date.now(),
            },
          };
          try {
            await this.metadata();
          } catch (e) {
            this.installed = old;
            throw e;
          }
          this.savedNames.delete(city.code);
        }
        for (const name of layers) await this.context(name, true);
        this.savedLayers = this.layers;
        this.installed = Object.fromEntries(
          Object.entries(this.installed).filter(([code]) =>
            this.catalog.some((c) => c.code === code),
          ),
        );
        this.checked = Date.now();
        await this.metadata();
        const keep = new Set([
          "active",
          ...layers.map(
            (name) => "context-" + (this.layers[name]?.hash || name),
          ),
          ...Object.values(this.installed).flatMap((c) =>
            c.files.map((p) => p.hash),
          ),
        ]);
        for (const key of await db.getAllKeys("files"))
          if (!keep.has(String(key))) await db.delete("files", key);
        this.status = "All maps up to date.";
        this.changed?.();
      };
      if (navigator.locks)
        await navigator.locks.request(
          "cw-map-update-" + this.owner,
          { signal: this.signal },
          run,
        );
      else await run();
    } catch (e) {
      this.checked = 0;
      this.status =
        e instanceof DOMException && e.name === "QuotaExceededError"
          ? "Free some storage and retry."
          : "Update interrupted. Saved maps are still available. Retry when connected.";
    } finally {
      this.busy = false;
    }
  }
  async remove(confirmed = false) {
    if (
      this.busy ||
      (!confirmed &&
        !confirm(
          "Remove downloaded maps and end automatic updates on this device? Your saved parking records will stay.",
        ))
    )
      return;
    this.guard();
    await (await this.db).clear("files");
    this.installed = {};
    this.savedLayers = {};
    this.savedNames.clear();
    this.requested = false;
    this.checked = 0;
    this.status = "Downloads removed.";
  }
  private async requestPart(p: Part) {
    if (!/^[0-9a-f]{64}$/.test(p.hash) || p.length > 8 * 1024 * 1024)
      throw Error("Invalid map file.");
    const raw = await (await this.get("files/" + p.hash + "/")).arrayBuffer();
    if (
      raw.byteLength !== p.length ||
      hex(await crypto.subtle.digest("SHA-256", raw)) !== p.hash
    )
      throw Error("Incomplete map file.");
    this.guard();
    return raw;
  }
  names(code: string) {
    const release = this.installed[code];
    if (!release) return;
    if (!this.savedNames.has(code))
      this.savedNames.set(
        code,
        [...new Set(release.files.flatMap((p) => p.streets))].sort(),
      );
    return this.savedNames.get(code);
  }
  async snapshot(code: string, filter?: Bounds | string) {
    const city =
      this.installed[code] || this.catalog.find((c) => c.code === code);
    if (!city) throw Error("Map unavailable.");
    const streets = new Map<string, Snapshot["streets"][number]["blocks"]>();
    const parts = city.files.filter((p) => {
      if (typeof filter === "string") return p.streets.includes(filter);
      if (!filter) return true;
      const [w, s, e, n] = p.bounds;
      return (
        filter.west <= e &&
        filter.east >= w &&
        filter.north >= s &&
        filter.south <= n
      );
    });
    for (const p of parts) {
      const data =
        (await this.read(p.hash).catch(() => undefined)) ??
        (await this.requestPart(p));
      const group: Snapshot["streets"] = JSON.parse(decoder.decode(data));
      for (const { name, blocks } of group) {
        if (typeof filter === "string" && name !== filter) continue;
        const kept =
          filter && typeof filter !== "string"
            ? blocks.filter((b) =>
                b.lines.some((line) => {
                  let w = Infinity,
                    e = -Infinity,
                    s = Infinity,
                    n = -Infinity;
                  for (let i = 0; i < line.length; i += 2) {
                    w = Math.min(w, line[i]);
                    e = Math.max(e, line[i]);
                    s = Math.min(s, line[i + 1]);
                    n = Math.max(n, line[i + 1]);
                  }
                  return (
                    filter.west <= e &&
                    filter.east >= w &&
                    filter.north >= s &&
                    filter.south <= n
                  );
                }),
              )
            : blocks;
        if (kept.length)
          streets.set(name, [...(streets.get(name) || []), ...kept]);
      }
    }
    this.guard();
    return {
      code,
      revision: city.revision,
      truncated: false,
      snapshot: {
        ...city.header,
        streets: Array.from(streets, ([name, blocks]) => ({
          name,
          blocks: blocks.sort((a, b) => a.block - b.block),
        })),
      },
    };
  }
}
