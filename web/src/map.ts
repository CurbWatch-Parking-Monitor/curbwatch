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
import type { Map as MapGL } from "maplibre-gl";
import {
  Block,
  BUFFALO,
  City,
  DC,
  Point,
  colors,
  nearest,
  places,
  SYR,
  windowAt,
} from "./risk.ts";
import { Icon } from "./icons";
import {
  blockZoom,
  Bounds,
  cityAt,
  contains,
  constrain,
  latitude,
  north,
  overview,
  Region,
  scaleAt,
  streetZoom,
  viewBounds,
} from "./region.ts";

type Shape = [string, number[], string];
@Component({
  selector: "cw-map",
  imports: [Icon],
  changeDetection: ChangeDetectionStrategy.Default,
  template: `
    <div #base class="map-base" aria-label="Street activity map">
      <div #labels>
        @for (p of cityPins; track p.code) {
          <button
            class="city-pin"
            [class.dc]="p.code === dc"
            [class.buffalo]="p.code === buffalo"
            [class.syracuse]="p.code === syracuse"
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
    <small class="credits">
      @if (wide) {
        Natural Earth · Buffalo, Syracuse, DC, Montgomery County &amp; NYC Open Data
      } @else {
        {{ city.data.attribution }}
        @if (city.code === syr) {
          ·
          <a
            href="https://www.openstreetmap.org/copyright"
            target="_blank"
            rel="noopener"
            >© OpenStreetMap</a
          >
        }
      }
    </small>
  `,
})
export class StreetMap {
  @Input({ required: true }) city!: City;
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
  @Output() chooseCity = new EventEmitter<string>();
  @Output() overviewChange = new EventEmitter<boolean>();
  @Output() viewportChange = new EventEmitter<
    { visible: Bounds; padded: Bounds } | undefined
  >();
  @ViewChild("base") base!: ElementRef<HTMLDivElement>;
  @ViewChild("labels") labels!: ElementRef<HTMLDivElement>;
  @ViewChild("surface") surface!: ElementRef<HTMLCanvasElement>;
  syr = SYR;
  dc = DC;
  sign?: Point;
  pin?: Point;
  dot?: Point;
  corner?: Point;
  zone = inject(NgZone);
  map?: MapGL;
  shapes: Shape[] = [];
  region?: Region;
  cityPins: { code: string; name: string; x: number; y: number }[] = [];
  readonly buffalo = BUFFALO;
  readonly syracuse = SYR;
  wide = false;
  fit = overview(innerWidth, innerHeight);
  center: Point = places[SYR].point;
  scale = 1;
  frame = 0;
  moveTimer?: number;
  private pointers = new Map<number, Point>();
  zoom = blockZoom;
  observer?: ResizeObserver;
  focus: Point = this.center;
  destroyed = false;
  async ngAfterViewInit() {
    const el = this.base.nativeElement;
    this.focus = this.active?.center || this.center;
    this.zone.runOutsideAngular(() => {
      this.observer = new ResizeObserver(() => {
        const fitted = this.zoom <= this.fit.zoom + 0.01;
        this.fit = overview(el.clientWidth, el.clientHeight);
        this.map?.resize();
        if (fitted) this.showAll();
        else if (this.wide) this.redraw();
        else this.fly(this.focus);
      });
      this.observer.observe(el);
      this.fly(this.focus);
      fetch("/region.json")
        .then((r) => r.json())
        .then((data) => {
          this.region = new Region(data);
          this.redraw();
        })
        .catch(() => {});
      fetch("/syracuse-context.json")
        .then((r) => r.json())
        .then((data) => {
          this.shapes = data;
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
        // MapLibre handles camera, multitouch and keyboard navigation. Draw the offline
        // layers in a single pass so devices without WebGL can use the same renderer.
        const map = (this.map = new lib.Map({
          container: el,
          style: { version: 8, sources: {}, layers: [] },
          center: this.center,
          zoom: this.zoom,
          minZoom: 4,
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
  ngOnChanges() {
    this.redraw();
  }
  ngOnDestroy() {
    this.destroyed = true;
    this.observer?.disconnect();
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
    if (this.zoom < streetZoom) return;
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
      r = Math.min(2, devicePixelRatio),
      g = c.getContext("2d")!;
    if (!w || !h) return;
    c.width = w * r;
    c.height = h * r;
    g.scale(r, r);
    const [lng, lat] = this.center,
      sx = (this.scale = scaleAt(this.zoom)),
      cy = north(lat);
    const x = (n: number) => w / 2 + (n - lng) * sx,
      y = (n: number) => h / 2 - (north(n) - cy) * sx;
    const project = (p?: Point): Point | undefined =>
      p ? [x(p[0]), y(p[1])] : undefined;
    const visible =
      this.zoom < 10 ||
      (this.zoom < streetZoom && this.city.code !== SYR && this.region)
        ? []
        : this.city.blocks.filter(
            ({ bounds: [a, b, c, d] }) =>
              x(c) > -40 && x(a) < w + 40 && y(d) < h + 40 && y(b) > -40,
          );
    const car = project(this.car);
    const carInView =
      car && car[0] >= 0 && car[0] < w && car[1] >= 0 && car[1] < h;
    const wide = this.zoom < streetZoom || (!visible.length && !carInView);
    const bounds =
      this.loaded &&
      this.zoom >= streetZoom &&
      (visible.length || cityAt(this.center) === this.city.code)
        ? viewBounds(this.center, this.zoom, w, h)
        : undefined;
    const extend = bounds && this.loaded && !contains(this.loaded, bounds);
    this.zone.run(() => {
      this.viewportChange.emit(
        extend &&
          this.allowRequests &&
          !this.map?.isMoving() &&
          !this.pointers.size
          ? {
              visible: bounds,
              padded: viewBounds(this.center, this.zoom, w, h, 96),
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
              x: x(point[0]),
              y: y(point[1]),
            }))
            .filter((p) => p.x >= 0 && p.x <= w && p.y >= 0 && p.y <= h)
        : [];
      this.sign = wide ? undefined : project(this.active?.center);
      this.pin = wide ? undefined : car;
      this.dot = wide ? undefined : project(this.gps);
      this.corner = wide ? undefined : project(this.ticketPin || undefined);
    });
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
    if (wide) this.region?.draw(g, x, y, this.zoom, dark);
    else if (extend && this.region && this.loaded && this.city.code !== SYR) {
      // Keep the cached street grid visible in the new margins until the
      // precise, selectable blocks arrive, including when offline.
      const b = this.loaded;
      g.save();
      g.beginPath();
      g.rect(0, 0, w, h);
      g.rect(
        x(b.west),
        y(b.north),
        x(b.east) - x(b.west),
        y(b.south) - y(b.north),
      );
      g.clip("evenodd");
      this.region.drawStreets(g, x, y, this.zoom, dark);
      g.restore();
    }
    const path = (a: number[]) => {
      g.moveTo(x(a[0]), y(a[1]));
      for (let i = 2; i < a.length; i += 2) g.lineTo(x(a[i]), y(a[i + 1]));
    };
    function stroke(color: string, width: number) {
      g.lineWidth = width;
      g.strokeStyle = color;
      g.stroke();
    }
    const size = Math.min(2.8, 2 ** (this.zoom - 16));
    const landmarks: Shape[] = [];
    g.lineJoin = "round";
    g.lineCap = "round";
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
      occupied.push([this.sign[0] - 96, this.sign[1] - 72, 192, 96]);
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
        occupied.push([p.x - 94, p.y - 62, 188, 76]);
      for (const [pop, name, lng, lat] of this.region?.towns || []) {
        if (this.zoom < 7 && pop < 200000) continue;
        if (x(lng) < 0 || x(lng) > w || y(lat) < 0 || y(lat) > h) continue;
        label(name, x(lng), y(lat), 0);
      }
      return;
    }
    const win = windowAt(
      this.minute * 60000,
      this.city.data.timeZone,
      this.hours,
    );
    const selected = this.active;
    // Paint all visible activity in one stroke per color. Drawing thousands
    // of separate paths during a wheel or pinch gesture stalls the camera.
    const activityColors = [...colors, "#4783d6"];
    const groups = activityColors.map(() => [] as Block[]);
    const highlights = new Set<Block>();
    for (const b of visible) {
      if (b === selected || this.ticket.includes(b)) continue;
      if (b.name === this.street) {
        highlights.add(b);
        continue;
      }
      const a = this.city.rate(b, win.day, win.start, win.count);
      if (a) groups[a.level].push(b);
      else if (b.weekdays && b.tickets) groups[3].push(b);
    }
    g.globalAlpha = this.classic ? 0.78 : 0.7;
    groups.forEach((blocks, i) => {
      g.beginPath();
      for (const b of blocks) b.lines.forEach(path);
      stroke(activityColors[i], Math.min(5, 3.8 * size));
    });
    g.globalAlpha = 1;
    if (selected) highlights.add(selected);
    for (const b of this.ticket) highlights.add(b);
    for (const b of highlights) {
      const focus = selected === b,
        isTicket = this.ticket.includes(b);
      const a = this.city.rate(b, win.day, win.start, win.count);
      const color = isTicket || (b.weekdays && b.tickets) ? "#2e6bff" : a ? colors[a.level] : "#999da5";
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
  }
}
