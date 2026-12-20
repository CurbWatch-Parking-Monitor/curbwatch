import {
  Component,
  Input,
  Output,
  EventEmitter,
  ElementRef,
  ViewChild,
  NgZone,
  inject,
  ChangeDetectionStrategy,
} from "@angular/core";
import type { OfflineMaps } from "./offline-maps";
import type { Map as MapGL } from "maplibre-gl";
import { basemap } from "./basemap.ts";
import {
  Block,
  BUFFALO,
  DC,
  City,
  MONTGOMERY,
  Point,
  colors,
  nearest,
  places,
  SYR,
  windowAt,
} from "./risk.ts";
import { Icon } from "./icons";
import {
  ActivityLayer,
  activityColors,
  activityWidth,
  blockZoom,
  Bounds,
  canvasRatio,
  cityAt,
  cityView,
  contains,
  constrain,
  gridZoom,
  latitude,
  mapPadding,
  MapView,
  north,
  overview,
  panOffset,
  Region,
  sameWindow,
  scaleAt,
  streetZoom,
  viewBounds,
} from "./region.ts";

type Shape = [string, number[], string];
type RoadLabel = [
  name: string,
  x: number,
  y: number,
  angle: number,
  length: number,
];
@Component({
  selector: "cw-map",
  imports: [Icon],
  changeDetection: ChangeDetectionStrategy.Default,
  template: `
    <div #base class="map-base" aria-label="Street activity map">
      <div #labels [class.continental]="scale < 55" [class.front-range]="scale >= 55 && scale < 140">
        @for (p of cityPins; track p.code) {
          <button
            class="city-pin"
            [class.dc]="p.code === dc"
            [class.buffalo]="p.code === buffalo"
            [class.syracuse]="p.code === syracuse"
            [attr.data-city]="p.code"
            [class.current]="city.code === p.code"
            [attr.aria-label]="'Explore ' + p.name"
            [style.left.px]="p.x"
            [style.top.px]="p.y"
            (click)="chooseCity.emit(p.code)"
          >
            {{ p.name }}<cw-icon name="right" />
          </button>
        }
      </div>
    </div>
    <canvas #surface aria-hidden="true"></canvas>
    @if (sign && active && !classic && !ticket.length) {
      <div class="blade" [style.left.px]="sign[0]" [style.top.px]="sign[1]">
        <span>{{ active.name }}</span>
        @if (active.block) {
          <b>{{ active.block }}</b>
        }
      </div>
    }
    @if (dot) {
      <i class="gps" [style.left.px]="dot[0]" [style.top.px]="dot[1]"></i>
    }
    @if (pin) {
      <button
        class="marker"
        aria-label="Show parked car"
        (click)="carTap.emit()"
        [style.left.px]="pin[0]"
        [style.top.px]="pin[1]"
      >
        <cw-icon name="car" />
      </button>
    }
    @if (corner) {
      <i class="marker" [style.left.px]="corner[0]" [style.top.px]="corner[1]">
        <cw-icon name="ticket" />
      </i>
    }
  `,
})
export class StreetMap {
  @Input({ required: true }) maps!: OfflineMaps;
  @Input({ required: true }) city!: City;
  @Input({ required: true }) offline!: City;
  @Input() activity?: ActivityLayer;
  @Input() allowRequests = true;
  @Input() loaded?: Bounds;
  @Input({ required: true }) cities!: [string, (typeof places)[string]][];
  @Input() active?: Block;
  @Input() car?: Point;
  @Input() gps?: Point;
  @Input() classic = false;
  @Input() dark = false;
  @Input() hours = 2;
  @Input() minute = 0;
  @Input() ticket: Block[] = [];
  @Input() ticketPin?: Point | null;
  @Input() street = "";
  @Output() select = new EventEmitter<Block>();
  @Output() carTap = new EventEmitter<void>();
  @Output() moved = new EventEmitter<Point>();
  @Output() explore = new EventEmitter<Point>();
  @Output() chooseCity = new EventEmitter<string>();
  @Output() overviewChange = new EventEmitter<boolean>();
  @Output() viewportChange = new EventEmitter<MapView | undefined>();
  @ViewChild("base") base!: ElementRef<HTMLDivElement>;
  @ViewChild("labels") labels!: ElementRef<HTMLDivElement>;
  @ViewChild("surface") surface!: ElementRef<HTMLCanvasElement>;
  sign?: Point;
  pin?: Point;
  dot?: Point;
  corner?: Point;
  zone = inject(NgZone);
  map?: MapGL;
  private vectorReady = false;
  private mapDark = false;
  private retry?: number;
  private readonly lifetime = new AbortController();
  shapes: Shape[] = [];
  bethesda?: {
    origin: Point;
    bounds: Bounds;
    path: Path2D;
    labels: RoadLabel[];
  };
  region?: Region;
  readonly dc = DC;
  readonly buffalo = BUFFALO;
  readonly syracuse = SYR;
  cityPins: { code: string; name: string; x: number; y: number }[] = [];
  wide = false;
  fit = overview(innerWidth, innerHeight);
  center: Point = places[SYR].point;
  scale = 1;
  frame = 0;
  moveTimer?: number;
  private pointers = new Map<number, Point>();
  private painted?: {
    center: Point;
    zoom: number;
    wide: boolean;
    covered: boolean;
    extend: boolean;
    ratio: number;
  };
  private padding = 0;
  zoom = blockZoom;
  observer?: ResizeObserver;
  focus: Point = this.center;
  destroyed = false;
  async ngAfterViewInit() {
    const el = this.base.nativeElement;
    // Move this single canvas under the DOM pins during a short pan. Its
    // overscan matches the extra extent already requested from the server.
    this.padding = mapPadding;
    const style = this.surface.nativeElement.style;
    style.inset = `-${mapPadding}px`;
    style.width = style.height = `calc(100% + ${2 * mapPadding}px)`;
    this.focus = this.active?.center || this.center;
    this.zone.runOutsideAngular(() => {
      this.observer = new ResizeObserver(() => {
        this.painted = undefined;
        const fitted = this.zoom <= this.fit.zoom + 0.01;
        this.fit = overview(el.clientWidth, el.clientHeight);
        // setPixelRatio also resizes the camera and WebGL drawing buffer.
        this.map?.setPixelRatio(
          canvasRatio(el.clientWidth, el.clientHeight, devicePixelRatio),
        );
        if (fitted) this.showAll();
        else if (this.wide) this.redraw();
        else this.fly(this.focus);
      });
      this.observer.observe(el);
      this.fly(this.focus);
      this.maps
        .context("region")
        .then((data) => {
          this.region = new Region(data);
          this.painted = undefined;
          this.redraw();
        })
        .catch(() => {});
      this.maps
        .context("syracuse-context")
        .then((data) => {
          this.shapes = data;
          this.painted = undefined;
          this.redraw();
        })
        .catch(() => {});
      this.maps
        .context("bethesda-context")
        .then(({ origin, bounds, path, labels }) => {
          this.bethesda = { origin, bounds, path: new Path2D(path), labels };
          this.painted = undefined;
          this.redraw();
        })
        .catch(() => {});
    });
    if (!document.createElement("canvas").getContext("webgl2")) {
      this.fallback(el);
      return;
    }
    try {
      const lib = await import("maplibre-gl");
      if (this.destroyed) return;
      this.zone.runOutsideAngular(() => {
        lib.setWorkerUrl("/map-worker.mjs");
        this.mapDark = this.dark;
        const map = (this.map = new lib.Map({
          container: el,
          style: basemap(this.dark),
          pixelRatio: canvasRatio(
            el.clientWidth,
            el.clientHeight,
            devicePixelRatio,
          ),
          transformRequest: (url) => ({
            url,
            credentials: "same-origin",
            referrerPolicy: "no-referrer",
          }),
          canvasContextAttributes: { powerPreference: "low-power" },
          center: this.center,
          zoom: this.zoom,
          minZoom: 0,
          maxZoom: 19,
          transformConstrain: (p, z) => {
            const { center, zoom } = constrain([p.lng, p.lat], z, this.fit);
            return { center: new lib.LngLat(...center), zoom };
          },
          attributionControl: false,
          dragRotate: false,
          pitchWithRotate: false,
          touchPitch: false,
          renderWorldCopies: false,
        }));
        this.watchBasemap(map);
        // Let wheel and pinch events over a city label reach the map handlers.
        map.getCanvasContainer().append(this.labels.nativeElement);
        map.touchZoomRotate.disableRotation();
        map.keyboard.disableRotation();
        let startZoom = this.zoom;
        map.on("movestart", () => (startZoom = this.zoom));
        map.on("move", () => {
          const c = map.getCenter();
          this.center = [c.lng, c.lat];
          this.zoom = map.getZoom();
          this.redraw();
        });
        map.on("click", (e) => {
          if (!(e.originalEvent.target as Element).closest("button"))
            this.pick([e.lngLat.lng, e.lngLat.lat]);
        });
        map.on("moveend", (e) => {
          this.redraw();
          if (e.originalEvent && this.zoom >= startZoom) this.reportMove();
        });
        this.fly(this.focus);
      });
    } catch {
      this.fallback(el);
    }
  }
  private basemapReady(ready: boolean) {
    if (ready === this.vectorReady || this.destroyed) return;
    this.vectorReady = ready;
    this.painted = undefined;
    this.redraw();
  }
  private watchBasemap(map: MapGL) {
    // A loaded style (or even an idle map) can contain only failed tiles.
    // Leave the bundled map in place until real vector data has rendered.
    let hasTiles = false;
    const reload = () => {
      clearTimeout(this.retry);
      this.retry = undefined;
      hasTiles = false;
      if (navigator.onLine && !this.destroyed)
        map.setStyle(basemap(this.dark), { diff: false });
    };
    const unavailable = () => {
      this.basemapReady(false);
      if (!this.retry && navigator.onLine && !this.destroyed)
        this.retry = window.setTimeout(reload, 30000);
    };
    map.on("sourcedata", (e) => {
      if (e.sourceId === "osm" && e.tile) hasTiles = true;
    });
    map.on("idle", () => {
      if (hasTiles && !this.retry && navigator.onLine) this.basemapReady(true);
    });
    map.on("error", unavailable);
    map.on("webglcontextlost", () => this.basemapReady(false));
    map.on("webglcontextrestored", reload);
    const { signal } = this.lifetime;
    window.addEventListener("offline", unavailable, { signal });
    window.addEventListener("online", reload, { signal });
  }
  ngOnChanges() {
    if (this.map && this.mapDark !== this.dark) {
      this.mapDark = this.dark;
      this.map.setStyle(basemap(this.dark));
    }
    this.painted = undefined;
    this.redraw();
  }
  ngOnDestroy() {
    this.destroyed = true;
    this.observer?.disconnect();
    this.lifetime.abort();
    clearTimeout(this.retry);
    this.map?.remove();
    clearTimeout(this.moveTimer);
    cancelAnimationFrame(this.frame);
  }
  redraw() {
    if (!this.frame)
      this.frame = requestAnimationFrame(() => {
        this.frame = 0;
        this.draw();
      });
  }
  showAll() {
    clearTimeout(this.moveTimer);
    this.basemapReady(false);
    this.center = this.fit.center;
    this.zoom = this.fit.zoom;
    this.scale = scaleAt(this.zoom);
    this.map?.jumpTo(this.fit);
    this.redraw();
  }
  reportMove() {
    if (this.zoom >= streetZoom)
      this.zone.run(() => this.moved.emit(this.center));
  }
  fly(p: Point) {
    clearTimeout(this.moveTimer);
    this.focus = p;
    const el = this.base?.nativeElement;
    if (!el) return;
    const w = el.clientWidth,
      h = el.clientHeight,
      narrow = w < 730;
    if (
      this.wide ||
      Math.abs(this.center[0] - p[0]) * this.scale > w / 2 ||
      Math.abs(north(this.center[1]) - north(p[1])) * this.scale > h / 2
    )
      this.basemapReady(false);
    if (this.wide || this.zoom < streetZoom) this.zoom = blockZoom;
    this.scale = scaleAt(this.zoom);
    const dx = narrow ? 0 : Math.min(165, w * 0.14),
      dy = narrow ? -Math.min(h * 0.235, 190) : -Math.min(90, h * 0.1);
    this.center = [
      p[0] - dx / this.scale,
      latitude(north(p[1]) + dy / this.scale),
    ];
    this.map?.jumpTo({ center: this.center, zoom: this.zoom });
    this.redraw();
  }
  pick(p: Point) {
    if (this.zoom < gridZoom) return;
    if (this.zoom < streetZoom) {
      if (cityAt(p)) this.zone.run(() => this.explore.emit(p));
      return;
    }
    const hit = nearest(
      p,
      this.city.blocks,
      Math.min(90, Math.max(16, 1800000 / this.scale)),
    )[0];
    if (hit) this.zone.run(() => this.select.emit(hit.b));
    else this.zone.run(() => this.moved.emit(p));
  }
  fallback(el: HTMLElement) {
    el.tabIndex = 0;
    const pointers = this.pointers;
    let travel = 0,
      startZoom = this.zoom;
    const gap = () => {
      const [a, b] = [...pointers.values()];
      return Math.hypot(a[0] - b[0], a[1] - b[1]) || 1;
    };
    const update = (
      dx: number,
      dy: number,
      dz = 0,
      anchorX = 0,
      anchorY = 0,
    ) => {
      const nextZoom = Math.max(this.fit.zoom, Math.min(19, this.zoom + dz));
      const shift = 1 / this.scale - 1 / scaleAt(nextZoom);
      const p: Point = [
        this.center[0] - dx / this.scale + anchorX * shift,
        latitude(north(this.center[1]) + dy / this.scale - anchorY * shift),
      ];
      const { center, zoom } = constrain(p, nextZoom, this.fit);
      this.center = center;
      this.zoom = zoom;
      this.scale = scaleAt(zoom);
      this.redraw();
    };
    el.onpointerdown = (e) => {
      if ((e.target as Element).closest("button")) return;
      if (!pointers.size) startZoom = this.zoom;
      el.setPointerCapture(e.pointerId);
      pointers.set(e.pointerId, [e.clientX, e.clientY]);
      travel = pointers.size > 1 ? 50 : 0;
    };
    el.onpointermove = (e) => {
      const prev = pointers.get(e.pointerId);
      if (!prev) return;
      const old = pointers.size === 2 ? gap() : 0;
      pointers.set(e.pointerId, [e.clientX, e.clientY]);
      const dx = e.clientX - prev[0],
        dy = e.clientY - prev[1];
      travel += Math.hypot(dx, dy);
      if (old) {
        const [a, b] = [...pointers.values()];
        update(
          dx / 2,
          dy / 2,
          Math.log2(gap() / old),
          (a[0] + b[0] - el.clientWidth) / 2,
          (a[1] + b[1] - el.clientHeight) / 2,
        );
      } else update(dx, dy);
    };
    el.onpointercancel = (e) => {
      pointers.delete(e.pointerId);
      this.redraw();
      travel = 50;
    };
    el.onpointerup = (e) => {
      if (!pointers.delete(e.pointerId)) return;
      this.redraw();
      if (travel < 6)
        this.pick([
          this.center[0] + (e.clientX - el.clientWidth / 2) / this.scale,
          latitude(
            north(this.center[1]) -
              (e.clientY - el.clientHeight / 2) / this.scale,
          ),
        ]);
      else if (!pointers.size && this.zoom >= startZoom) this.reportMove();
    };
    el.onwheel = (e) => {
      e.preventDefault();
      update(
        0,
        0,
        -e.deltaY / 400,
        e.clientX - el.clientWidth / 2,
        e.clientY - el.clientHeight / 2,
      );
      clearTimeout(this.moveTimer);
      if (e.deltaY < 0)
        this.moveTimer = window.setTimeout(() => this.reportMove(), 200);
    };
    el.onkeydown = (e) => {
      const k = e.key;
      if (
        ![
          "ArrowLeft",
          "ArrowRight",
          "ArrowUp",
          "ArrowDown",
          "+",
          "=",
          "-",
        ].includes(k)
      )
        return;
      e.preventDefault();
      update(
        k === "ArrowLeft" ? 80 : k === "ArrowRight" ? -80 : 0,
        k === "ArrowUp" ? 80 : k === "ArrowDown" ? -80 : 0,
        k === "+" || k === "=" ? 1 : k === "-" ? -1 : 0,
      );
      if (k !== "-") this.reportMove();
    };
  }
  draw() {
    if (!this.surface || this.destroyed) return;
    const c = this.surface.nativeElement,
      w = c.clientWidth,
      h = c.clientHeight,
      pad = this.padding,
      width = w - 2 * pad,
      height = h - 2 * pad;
    if (width <= 0 || height <= 0) return;
    const [lng, lat] = this.center,
      sx = (this.scale = scaleAt(this.zoom)),
      cy = north(lat);
    const x = (n: number) => w / 2 + (n - lng) * sx,
      y = (n: number) => h / 2 - (north(n) - cy) * sx;
    const project = (p?: Point): Point | undefined =>
      p ? [x(p[0]) - pad, y(p[1]) - pad] : undefined;
    const overview = this.zoom < streetZoom;
    const bounds = viewBounds(this.center, this.zoom, width, height);
    const padded = viewBounds(
      this.center,
      this.zoom,
      width,
      height,
      mapPadding,
    );
    // Syracuse's full grid and activity are available at both scales offline.
    const local = overview ? this.offline : this.city;
    const visible =
      this.zoom < gridZoom || (overview && !cityView(SYR, padded))
        ? []
        : local.blocks.filter(
            ({ bounds: [a, b, c, d] }) =>
              x(c) > -40 && x(a) < w + 40 && y(d) < h + 40 && y(b) > -40,
          );
    const car = project(this.car);
    const carInView =
      car && car[0] >= 0 && car[0] < width && car[1] >= 0 && car[1] < height;
    const win = windowAt(this.minute * 60000, local.data.timeZone, this.hours);
    const layer =
      overview &&
      this.zoom >= gridZoom &&
      sameWindow(this.activity?.window, win)
        ? this.activity
        : undefined;
    const covered = !!layer && contains(layer.bounds, bounds);
    const extend = overview
      ? this.zoom >= gridZoom &&
        !covered &&
        this.cities.some(([id]) => id !== SYR && cityView(id, bounds))
      : this.city !== this.offline &&
        (!this.loaded || !contains(this.loaded, bounds)) &&
        (visible.length > 0 || !!cityView(this.city.code, bounds));
    // Panning past the last response shouldn't flash the city picker.
    const wide = overview || (!visible.length && !carInView && !extend);
    this.zone.run(() => {
      this.viewportChange.emit(
        extend &&
          this.allowRequests &&
          !this.map?.isMoving() &&
          !this.pointers.size
          ? {
              visible: bounds,
              padded,
              window: overview ? win : undefined,
            }
          : undefined,
      );
      if (wide !== this.wide) {
        this.wide = wide;
        this.overviewChange.emit(wide);
      }
      this.cityPins = wide
        ? this.cities
            .map(([code, { name, point }]) => ({
              code,
              name,
              x: x(point[0]) - pad,
              y: y(point[1]) - pad,
            }))
            .filter(
              (p) => p.x >= 0 && p.x <= width && p.y >= 0 && p.y <= height,
            )
        : [];
      // All cities remain selectable in the picker. Keep nearby Maryland
      // labels from covering one another or DC at regional zooms.
      this.cityPins = this.cityPins.filter((pin, i, pins) =>
        !pin.code.startsWith("us-md-") || pin.code === MONTGOMERY ||
        !pins.slice(0, i).some((p) =>
          Math.abs(p.x - pin.x) < 190 && Math.abs(p.y - pin.y) < 54,
        ),
      );
      this.sign = wide ? undefined : project(this.active?.center);
      this.pin = wide ? undefined : car;
      this.dot = wide ? undefined : project(this.gps);
      this.corner = wide ? undefined : project(this.ticketPin || undefined);
    });
    // On dense overviews, one pixel per CSS pixel keeps the lines legible
    // without multiplying the raster work on high-DPI phones.
    const r = canvasRatio(w, h, layer?.dense ? 1 : devicePixelRatio);
    const last = this.painted;
    if (
      pad &&
      last &&
      last.zoom === this.zoom &&
      last.ratio === r &&
      last.wide === wide &&
      last.covered === covered &&
      last.extend === extend
    ) {
      const offset = panOffset(last.center, this.center, this.zoom);
      if (offset) {
        c.style.transform = `translate3d(${offset[0]}px,${offset[1]}px,0)`;
        return;
      }
    }
    this.painted = {
      center: this.center,
      zoom: this.zoom,
      wide,
      covered,
      extend,
      ratio: r,
    };
    if (pad) c.style.transform = "";
    const g = c.getContext("2d")!;
    c.width = Math.round(w * r);
    c.height = Math.round(h * r);
    g.scale(c.width / w, c.height / h);
    const path = (a: number[]) => {
      g.moveTo(x(a[0]), y(a[1]));
      for (let i = 2; i < a.length; i += 2) g.lineTo(x(a[i]), y(a[i + 1]));
    };
    function stroke(color: string, width: number) {
      g.lineWidth = width;
      g.strokeStyle = color;
      g.stroke();
    }
    g.lineJoin = g.lineCap = "round";
    if (!this.vectorReady) {
      // An empty activity response covers the request but supplies no streets.
      this.drawBundled(
        g,
        x,
        y,
        visible,
        wide,
        covered && !layer?.empty,
        extend,
        path,
        stroke,
      );
    }
    layer?.draw(g, this.center, this.zoom, this.dark, this.vectorReady);
    const selected = this.active;
    // Paint all visible activity in one stroke per color. Drawing thousands
    // of separate paths during a wheel or pinch gesture stalls the camera.
    const groups = activityColors.map(() => [] as Block[]);
    const highlights = new Set<Block>();
    for (const b of visible) {
      if (!wide && (b === selected || this.ticket.includes(b))) continue;
      if (!wide && b.name === this.street) {
        highlights.add(b);
        continue;
      }
      const a = local.rate(b, win.day, win.start, win.count);
      if (a) groups[a.level].push(b);
      else if (b.weekdays && b.tickets) groups[3].push(b);
    }
    g.globalAlpha = this.vectorReady
      ? 0.92
      : wide
        ? 0.85
        : this.classic
          ? 0.78
          : 0.7;
    if (local.streetsOnly) {
      g.beginPath();
      for (const b of visible) b.lines.forEach(path);
      stroke("#92969c", activityWidth(this.zoom, this.vectorReady));
    }
    groups.forEach((blocks, i) => {
      g.beginPath();
      for (const b of blocks) b.lines.forEach(path);
      stroke(activityColors[i], activityWidth(this.zoom, this.vectorReady));
    });
    g.globalAlpha = 1;
    if (wide) return;
    if (selected) highlights.add(selected);
    for (const b of this.ticket) highlights.add(b);
    for (const b of highlights) {
      const focus = selected === b,
        isTicket = this.ticket.includes(b);
      const a = this.city.rate(b, win.day, win.start, win.count);
      const color =
        this.city.streetsOnly ? "#858990" :
        isTicket || (b.weekdays && b.tickets)
          ? "#2e6bff"
          : a
            ? colors[a.level]
            : "#999da5";
      g.beginPath();
      b.lines.forEach(path);
      if (focus || isTicket) {
        stroke("#fff", 15);
        if (!this.classic) stroke("#16363f", 12);
        stroke(color, 9);
        if (!this.classic && !isTicket && this.zoom > 14) {
          g.setLineDash([4, 6]);
          stroke("#ffffffed", 1.4);
          g.setLineDash([]);
        }
      } else stroke(color, 7);
    }
  }

  private drawBundled(
    g: CanvasRenderingContext2D,
    x: (lng: number) => number,
    y: (lat: number) => number,
    visible: Block[],
    wide: boolean,
    covered: boolean,
    extend: boolean,
    path: (line: number[]) => void,
    stroke: (color: string, width: number) => void,
  ) {
    const w = g.canvas.clientWidth,
      h = g.canvas.clientHeight;
    const pad = this.padding,
      sx = this.scale;
    const padded = viewBounds(this.center, this.zoom, w, h);
    const selected = this.active;
    const dark = this.dark,
      palette: Record<string, string> = dark
        ? {
            base: "#242932",
            building: "#303740",
            road: "#494f5c",
            edge: "#343a44",
            park: "#20453b",
            water: "#16384f",
            trail: "#3a424a",
            lot: "#292f38",
          }
        : {
            base: "#f6f4ed",
            building: "#e9e5d9",
            road: "#ffffff",
            edge: "#e1ded4",
            park: "#d1eabd",
            water: "#b2ddfa",
            trail: "#fffefa",
            lot: "#f0ede5",
          };
    g.fillStyle = palette["base"];
    g.fillRect(0, 0, w, h);
    if (wide) {
      this.region?.draw(g, x, y, this.zoom, dark, !covered);
    } else if (this.city.code === MONTGOMERY) {
      // A county viewport never includes the blocks across the DC line.
      g.save();
      g.globalAlpha = 0.6;
      this.region?.drawStreets(g, x, y, this.zoom, dark);
      g.restore();
    } else if (extend && this.region && this.city.code !== SYR) {
      // Keep the cached street grid visible in the new margins until the
      // precise, selectable blocks arrive, including when offline.
      const b = this.loaded;
      g.save();
      if (b) {
        g.beginPath();
        g.rect(0, 0, w, h);
        g.rect(
          x(b.west),
          y(b.north),
          x(b.east) - x(b.west),
          y(b.south) - y(b.north),
        );
        g.clip("evenodd");
      }
      this.region.drawStreets(g, x, y, this.zoom, dark);
      g.restore();
    }
    const size = Math.min(2.8, 2 ** (this.zoom - 16));
    // The county's parking blocks cover only downtown. Keep the surrounding
    // roads underneath both API layers, independent of their request bounds.
    const county = this.bethesda?.bounds;
    const context =
      this.zoom >= gridZoom &&
      county &&
      padded.west < county.east &&
      padded.east > county.west &&
      padded.south < county.north &&
      padded.north > county.south
        ? this.bethesda
        : undefined;
    const unit = sx / 1e6;
    const ox = context ? x(context.origin[0]) : 0;
    const oy = context ? y(context.origin[1]) : 0;
    if (context) {
      g.save();
      g.translate(ox, oy);
      g.scale(unit, unit);
      g.lineJoin = g.lineCap = "round";
      g.strokeStyle = dark ? "#404956" : "#d4d1c6";
      g.lineWidth = Math.max(0.5, Math.min(8, size * 8)) / unit;
      g.stroke(context.path);
      g.restore();
    }
    const landmarks: Shape[] = [];
    if (this.city.code === SYR && !wide) {
      const groups: Record<string, number[][]> = {};
      for (const shape of this.shapes) {
        const [kind, line, label] = shape;
        if (
          !line.some(
            (v, i) =>
              i % 2 === 0 &&
              Math.abs(x(v) - w / 2) < w / 2 + 100 &&
              Math.abs(y(line[i + 1]) - h / 2) < h / 2 + 100,
          )
        )
          continue;
        (groups[kind] ??= []).push(line);
        if (label) landmarks.push(shape);
      }
      for (const kind of [
        "park",
        "water",
        "lot",
        "trail",
        "road",
        "building",
      ]) {
        g.beginPath();
        for (const a of groups[kind] || []) path(a);
        if (kind === "road" || kind === "trail")
          stroke(palette[kind], size * (kind === "road" ? 4 : 1.6));
        else {
          g.fillStyle = palette[kind];
          g.fill();
        }
      }
    }
    const roads = visible.flatMap((b) => b.lines);
    g.beginPath();
    roads.forEach(path);
    if (!wide) stroke(palette["edge"], size * 15 + 2);
    stroke(
      wide && dark ? "#626e7c" : palette["road"],
      Math.max(0.5, size * 15),
    );
    const occupied: number[][] = [];
    if (this.sign)
      occupied.push([
        this.sign[0] + pad - 96,
        this.sign[1] + pad - 72,
        192,
        96,
      ]);
    const label = (
      text: string,
      X: number,
      Y: number,
      angle: number,
      park = false,
    ) => {
      g.font = (park ? "650 15px" : "550 12.5px") + " system-ui";
      const length = g.measureText(text).width;
      const W = Math.abs(Math.cos(angle)) * length + 22,
        H = Math.abs(Math.sin(angle)) * length + 32;
      if (
        X < W / 2 ||
        Y < H / 2 ||
        X > w - W / 2 ||
        Y > h - H / 2 ||
        occupied.some(
          ([l, t, d, f]) =>
            X + W / 2 > l &&
            X - W / 2 < l + d &&
            Y + H / 2 > t &&
            Y - H / 2 < t + f,
        )
      )
        return false;
      occupied.push([X - W / 2, Y - H / 2, W, H]);
      g.save();
      g.translate(X, Y);
      g.rotate(angle);
      g.textAlign = "center";
      g.textBaseline = "middle";
      g.strokeStyle = dark ? "#202531" : "#ffffffef";
      g.lineWidth = 3;
      g.strokeText(text, 0, 0);
      g.fillStyle = dark ? "#e0e6ef" : park ? "#337349" : "#343842";
      g.fillText(text, 0, 0);
      g.restore();
      return true;
    };
    if (wide) {
      for (const p of this.cityPins)
        occupied.push([p.x + pad - 94, p.y + pad - 62, 188, 76]);
      for (const [pop, name, lng, lat] of this.region?.towns || []) {
        if (this.zoom < 7 && pop < 200000) continue;
        if (x(lng) < 0 || x(lng) > w || y(lat) < 0 || y(lat) > h) continue;
        label(name, x(lng), y(lat), 0);
      }
      return;
    }
    const used = new Set<string>();
    const sorted = visible
      .map((b) => {
        const X = x(b.center[0]),
          Y = y(b.center[1]);
        return { b, X, Y, distance: (X - w / 2) ** 2 + (Y - h / 2) ** 2 };
      })
      .sort((a, b) => a.distance - b.distance);
    for (const { b, X, Y } of sorted) {
      if (used.has(b.name) || b === selected) continue;
      const l = b.lines[0],
        dx = x(l.at(-2)!) - x(l[0]),
        dy = y(l.at(-1)!) - y(l[1]);
      if (Math.hypot(dx, dy) < b.name.length * 6) continue;
      const angle = Math.atan(dy / (dx || 0.01));
      if (
        label(b.name, X + Math.sin(angle) * 10, Y - Math.cos(angle) * 10, angle)
      )
        used.add(b.name);
    }
    for (const [, a, name] of landmarks) label(name, x(a[0]), y(a[1]), 0, true);
    if (context) {
      g.globalAlpha = 0.72;
      for (const [name, dx, dy, angle, length] of context.labels) {
        if (length * unit < 40) break;
        if (
          name === selected?.name ||
          used.has(name) ||
          length * unit < name.length * 7
        )
          continue;
        if (label(name, ox + dx * unit, oy + dy * unit, angle))
          used.add(name);
      }
      g.globalAlpha = 1;
    }
  }
}
