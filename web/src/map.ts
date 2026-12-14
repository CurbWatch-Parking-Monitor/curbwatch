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
  City,
  Point,
  colors,
  nearest,
  places,
  SYR,
  windowAt,
} from "./risk.ts";
import { Icon } from "./icons";

type Shape = [string, number[], string];
@Component({
  selector: "cw-map",
  imports: [Icon],
  changeDetection: ChangeDetectionStrategy.Default,
  template:
    '<div #base class="map-base" aria-label="Street activity map"></div><canvas #surface aria-hidden="true"></canvas>' +
    '@if(sign && active && !classic && !ticket.length){<div class="blade" [style.left.px]="sign[0]" [style.top.px]="sign[1]"><span>{{active.name}}</span>@if(active.block){<b>{{active.block}}</b>}</div>}' +
    '@if(dot){<i class="gps" [style.left.px]="dot[0]" [style.top.px]="dot[1]"></i>}' +
    '@if(pin){<button class="marker" aria-label="Show parked car" (click)="carTap.emit()" [style.left.px]="pin[0]" [style.top.px]="pin[1]"><cw-icon name="car"/></button>}' +
    '@if(corner){<i class="marker" [style.left.px]="corner[0]" [style.top.px]="corner[1]"><cw-icon name="ticket"/></i>}' +
    '<small class="credits">{{city.data.attribution}} @if(city.code===syr){ · <a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">© OpenStreetMap</a>}</small>',
})
export class StreetMap {
  @Input({ required: true }) city!: City;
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
  @ViewChild("base") base!: ElementRef<HTMLDivElement>;
  @ViewChild("surface") surface!: ElementRef<HTMLCanvasElement>;
  syr = SYR;
  sign?: Point;
  pin?: Point;
  dot?: Point;
  corner?: Point;
  zone = inject(NgZone);
  map?: MapGL;
  shapes: Shape[] = [];
  center: Point = places[SYR].point;
  scale = 1;
  frame = 0;
  zoom = 16.25;
  observer?: ResizeObserver;
  focus: Point = this.center;
  destroyed = false;
  async ngAfterViewInit() {
    const el = this.base.nativeElement;
    this.focus = this.active?.center || this.center;
    this.zone.runOutsideAngular(() => {
      this.observer = new ResizeObserver(() => {
        this.map?.resize();
        this.fly(this.focus);
      });
      this.observer.observe(el);
      this.fly(this.focus);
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
          minZoom: 12,
          maxZoom: 19,
          attributionControl: false,
          dragRotate: false,
          pitchWithRotate: false,
          touchPitch: false,
          renderWorldCopies: false,
        }));
        map.touchZoomRotate.disableRotation();
        map.on("move", () => {
          const c = map.getCenter();
          this.center = [c.lng, c.lat];
          this.zoom = map.getZoom();
          this.redraw();
        });
        map.on("click", (e) => this.pick([e.lngLat.lng, e.lngLat.lat]));
        map.on("moveend", (e) => {
          if (e.originalEvent)
            this.zone.run(() => this.moved.emit(this.center));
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
    cancelAnimationFrame(this.frame);
  }
  redraw() {
    if (!this.frame)
      this.frame = requestAnimationFrame(() => {
        this.frame = 0;
        this.draw();
      });
  }
  fly(p: Point, zoom?: number) {
    this.focus = p;
    const el = this.base?.nativeElement;
    if (!el) return;
    const w = el.clientWidth,
      h = el.clientHeight,
      narrow = w < 730;
    this.zoom = zoom ?? this.zoom;
    this.scale = (512 * 2 ** this.zoom) / 360;
    const dx = narrow ? 0 : Math.min(165, w * 0.14),
      dy = narrow ? -Math.min(h * 0.235, 190) : -Math.min(90, h * 0.1);
    this.center = [
      p[0] - dx / this.scale,
      p[1] + (dy * Math.cos((p[1] * Math.PI) / 180)) / this.scale,
    ];
    this.map?.jumpTo({ center: this.center, zoom: this.zoom });
    this.redraw();
  }
  pick(p: Point) {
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
    const pointers = new Map<number, Point>();
    let travel = 0;
    const gap = () => {
      const [a, b] = [...pointers.values()];
      return Math.hypot(a[0] - b[0], a[1] - b[1]) || 1;
    };
    const update = (dx: number, dy: number, dz = 0) => {
      this.center = [
        this.center[0] - dx / this.scale,
        this.center[1] +
          (dy * Math.cos((this.center[1] * Math.PI) / 180)) / this.scale,
      ];
      this.zoom = Math.max(12, Math.min(19, this.zoom + dz));
      this.redraw();
    };
    el.onpointerdown = (e) => {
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
      if (old) update(0, 0, Math.log2(gap() / old));
      else update(dx, dy);
    };
    el.onpointercancel = (e) => {
      pointers.delete(e.pointerId);
      travel = 50;
    };
    el.onpointerup = (e) => {
      pointers.delete(e.pointerId);
      if (travel < 6)
        this.pick([
          this.center[0] + (e.clientX - el.clientWidth / 2) / this.scale,
          this.center[1] -
            ((e.clientY - el.clientHeight / 2) *
              Math.cos((this.center[1] * Math.PI) / 180)) /
              this.scale,
        ]);
      else if (!pointers.size) this.moved.emit(this.center);
    };
    el.onwheel = (e) => {
      e.preventDefault();
      update(0, 0, -e.deltaY / 400);
    };
    el.onkeydown = (e) => {
      const k = e.key;
      update(
        k === "ArrowLeft" ? 80 : k === "ArrowRight" ? -80 : 0,
        k === "ArrowUp" ? 80 : k === "ArrowDown" ? -80 : 0,
        k === "+" ? 1 : k === "-" ? -1 : 0,
      );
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
      sx = (this.scale = (512 * 2 ** this.zoom) / 360),
      sy = sx / Math.cos((lat * Math.PI) / 180);
    const x = (n: number) => w / 2 + (n - lng) * sx,
      y = (n: number) => h / 2 - (n - lat) * sy;
    const project = (p?: Point): Point | undefined =>
      p ? [x(p[0]), y(p[1])] : undefined;
    this.zone.run(() => {
      this.sign = project(this.active?.center);
      this.pin = project(this.car);
      this.dot = project(this.gps);
      this.corner = project(this.ticketPin || undefined);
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
    const path = (a: number[]) => {
      g.moveTo(x(a[0]), y(a[1]));
      for (let i = 2; i < a.length; i += 2) g.lineTo(x(a[i]), y(a[i + 1]));
    };
    function stroke(color: string, width: number) {
      g.lineWidth = width;
      g.strokeStyle = color;
      g.stroke();
    }
    const size = Math.max(0.45, Math.min(2.8, 2 ** (this.zoom - 16)));
    const landmarks: Shape[] = [];
    g.lineJoin = "round";
    g.lineCap = "round";
    if (this.city.code === SYR && this.zoom > 13) {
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
    const visible = this.city.blocks.filter(
      ({ bounds: [a, b, c, d] }) =>
        x(c) > -40 && x(a) < w + 40 && y(d) < h + 40 && y(b) > -40,
    );
    const roads = visible.flatMap((b) => b.lines);
    g.beginPath();
    roads.forEach(path);
    stroke(palette["edge"], size * 15 + 2);
    stroke(palette["road"], size * 15);
    const win = windowAt(
      this.minute * 60000,
      this.city.data.timeZone,
      this.hours,
    );
    const selected = this.active;
    const sorted = visible.sort(
      (a, b) =>
        Math.hypot(x(a.center[0]) - w / 2, y(a.center[1]) - h / 2) -
        Math.hypot(x(b.center[0]) - w / 2, y(b.center[1]) - h / 2),
    );
    for (const b of [
      ...sorted.slice(0, 200),
      ...(selected ? [selected] : []),
      ...this.ticket,
    ]) {
      const focus = selected === b,
        isTicket = this.ticket.includes(b),
        street = b.name === this.street;
      const a = this.city.rate(b, win.day, win.start, win.count);
      if (!a && !focus && !street && !isTicket) continue;
      const color = isTicket ? "#2e6bff" : a ? colors[a.level] : "#999da5";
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
      } else {
        g.globalAlpha = street ? 1 : this.classic ? 0.78 : 0.7;
        stroke(color, street ? 7 : Math.min(5, 3.8 * size));
        g.globalAlpha = 1;
      }
    }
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
    const used = new Set<string>();
    for (const b of sorted) {
      if (used.has(b.name) || b === selected) continue;
      const l = b.lines[0],
        X = x(b.center[0]),
        Y = y(b.center[1]),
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
