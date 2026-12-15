import {
  Component,
  ViewChild,
  inject,
  isDevMode,
  HostListener,
  ChangeDetectionStrategy,
} from "@angular/core";
import { FormsModule } from "@angular/forms";
import { NgTemplateOutlet } from "@angular/common";
import { StreetMap } from "./map";
import { HourlyChart } from "./hourly-chart";
import { Bounds, cityAt, contains, splitView, streetZoom } from "./region.ts";
import { Icon } from "./icons";
import { Settings } from "./settings";
import { Garage } from "./garage";
import {
  City,
  Block,
  Snapshot,
  AreaResult,
  Point,
  SYR,
  places,
  parts,
  clock,
  hour,
  hr,
  durations,
  windowAt,
  days,
  nearest,
  match,
  distance,
  levels,
  locateTicket,
} from "./risk.ts";
import { Store, Stay, CityInfo, message, end, owed, reminderTimes } from "./store";

type Tab = "risk" | "parked" | "vehicles" | "search";
type Size = "peek" | "summary" | "full";
const empty: Block[] = [];
@Component({
  selector: "cw-parking",
  imports: [
    FormsModule,
    NgTemplateOutlet,
    StreetMap,
    HourlyChart,
    Icon,
    Settings,
    Garage,
  ],
  templateUrl: "./app.html",
  changeDetection: ChangeDetectionStrategy.Default,
})
export class App {
  @ViewChild(StreetMap) map?: StreetMap;
  @ViewChild(Garage) garage?: Garage;
  store = inject(Store);
  tab: Tab = "risk";
  size: Size = "summary";
  settings = "";
  previous: Tab = "risk";
  places = Object.entries(places).filter(([code]) => code === SYR);
  overview = false;
  syr = SYR;
  end = end;
  city!: City;
  offline!: City;
  block?: Block;
  onBlock = false;
  pin?: Point;
  accuracy = Infinity;
  follow = false;
  watch?: number;
  lastFix?: Point;
  lastQuery = 0;
  waiting = false;
  request = 0;
  nearby = false;
  useNearby = false;
  coverage = "";
  truncated = false;
  neighborhood?: {
    base: City;
    revision: string;
    loaded: Bounds;
    pending?: Bounds;
  };
  private viewTimer?: number;
  failed = false;
  options: ReturnType<typeof nearest> = [];
  now = Date.now();
  minute = Math.floor(this.now / 60000);
  hours = 2;
  durations = durations;
  levels = levels;
  days = days;
  hour = hour;
  week = false;
  slot = 0;
  grid = Array.from({ length: 168 }, (_, i) => i);
  ticks = this.grid.slice(0, 24);
  search = "";
  street = "";
  insights?: ReturnType<City["totals"]>;
  busy: ReturnType<City["insight"]> = [];
  ticket = empty;
  ticketPin?: Point | null;
  offset = 0;
  drag?: { start: number; time: number };
  pending = false;
  media = matchMedia("(prefers-color-scheme: dark)");
  worker?: ServiceWorker;
  install?: Event & { prompt: () => Promise<void> };
  online = navigator.onLine;
  previousTick = Date.now();
  private lifetime = new AbortController();
  private timer?: number;
  get dark() {
    return (
      this.store.profile.theme === "dark" ||
      (this.store.profile.theme === "system" && this.media.matches)
    );
  }
  get stay() {
    return this.store.current;
  }
  get balance() {
    return this.store.cars.some((c) => owed(c) > 0);
  }
  get alternatives() {
    return this.pin
      ? nearest(this.pin, this.city.blocks, 120)
          .filter((x) => x.b !== this.block)
          .slice(0, 3)
      : [];
  }
  get stayBlock() {
    const s = this.stay;
    if (!s || s.code !== this.city.code) return;
    return this.city.blocks.find((b) =>
      s.key ? b.key === s.key : b.id === s.block,
    );
  }
  get filtered() {
    const q = this.search.trim().toLowerCase();
    return [...this.city.streets.keys()]
      .filter((n) => n.toLowerCase().includes(q))
      .sort();
  }
  get zone() {
    return this.city.data.timeZone;
  }
  get date() {
    return parts(this.now, this.zone);
  }
  get window() {
    return windowAt(this.now, this.zone, this.hours);
  }
  get result() {
    return this.block && this.city.activity(this.block, this.now, this.hours);
  }
  get better() {
    return this.block && this.city.better(this.block, this.now, this.hours);
  }
  get timeLeft() {
    const min = Math.max(
      0,
      Math.ceil(((this.stay ? end(this.stay) : 0) - this.now) / 60000),
    );
    return min >= 60
      ? Math.floor(min / 60) + "h " + (min % 60) + "m"
      : min
        ? min + " min"
        : "Time’s up";
  }
  get remaining() {
    return this.stay
      ? Math.max(
          0,
          Math.min(
            100,
            ((end(this.stay) - this.now) / (this.stay.hours * hr)) * 100,
          ),
        )
      : 0;
  }
  time(t: number) {
    return clock(t, this.zone);
  }
  async refreshCoverage() {
    const available = new Set([SYR]);
    if (navigator.onLine) {
      try {
        const response = await this.store.private<{ results: CityInfo[] }>(
          "cities/",
        );
        for (const { code } of response.results) available.add(code);
      } catch {
        // The bundled Syracuse map remains usable without the city catalog.
      }
    }
    this.places = Object.entries(places).filter(([code]) =>
      available.has(code),
    );
  }
  async ngOnInit() {
    void this.refreshCoverage();
    if (["#login", "#signup"].includes(location.hash))
      history.replaceState(null, "", location.pathname);
    const { signal } = this.lifetime;
    this.media.addEventListener("change", () => (this.now = Date.now()), {
      signal,
    });
    void this.store.findLegacy();
    try {
      const data: Snapshot = await (
        await fetch("/syracuse.json", { signal })
      ).json();

      if (signal.aborted) return;
      this.offline = new City(data);
      this.showSyracuse();
      this.insights = this.city.totals();
      this.pickSlot(this.date.day * 24 + this.date.hour);
    } catch {
      this.failed = true;
      return;
    }
    await this.expire();
    if (signal.aborted) return;
    if (this.stay) {
      if (this.stayBlock) this.block = this.stayBlock;
      this.hours = durations.includes(this.stay.hours) ? this.stay.hours : 2;
    }
    if (this.stay && !location.hash) {
      this.tab = "parked";
      this.showCar();
    } else this.route();
    this.timer = window.setInterval(() => this.tick(), 5000);
    if ("serviceWorker" in navigator && !isDevMode()) {
      navigator.serviceWorker
        .register("/sw.js")
        .then((reg) => {
          if (reg.waiting) this.worker = reg.waiting;
          reg.addEventListener(
            "updatefound",
            () => {
              const worker = reg.installing;
              if (worker)
                worker.addEventListener(
                  "statechange",
                  () => {
                    if (
                      worker.state === "installed" &&
                      navigator.serviceWorker.controller
                    )
                      this.worker = worker;
                  },
                  { signal },
                );
            },
            { signal },
          );
        })
        .catch(() =>
          this.store.notify(
            "Offline installation failed. Reconnect and reload.",
          ),
        );
    }
    this.useNearby = !!this.store.profile.nearby;
    if (this.useNearby && !this.stay && this.tab === "risk" && !this.settings)
      this.locate(true);
  }
  ngOnDestroy() {
    this.lifetime.abort();
    window.clearTimeout(this.viewTimer);
    this.neighborhood = undefined;
    window.clearInterval(this.timer);
    if (this.watch !== undefined) navigator.geolocation.clearWatch(this.watch);
    this.request++;
  }
  async expire() {
    const s = this.stay;
    if (s && this.now >= end(s) + 24 * hr)
      await this.store.writeStay({ ...s, current: false }).catch(() => {});
  }
  tick() {
    this.now = Date.now();
    if (this.now >= this.store.expiresAt) {
      this.store.setUser();
      return;
    }
    this.minute = Math.floor(this.now / 60000);
    const s = this.stay;
    if (s && this.now >= end(s) + 24 * hr) void this.expire();
    if (s && this.store.profile.remind) {
      const times = reminderTimes(s);
      // A sleeping tab may resume after more than one reminder has passed.
      const event = (["ended", "ending", "rise"] as const).find(
        (key) => times[key] > this.previousTick && times[key] <= this.now,
      );
      if (event) this.remind(s, event);
    }
    this.previousTick = this.now;
  }
  private remind(s: Stay, event: keyof ReturnType<typeof reminderTimes>) {
    const allowed = this.store.notificationPermission === "granted";
    if (
      allowed &&
      this.store.profile.remote &&
      this.store.supportsPush &&
      navigator.onLine
    )
      return;
    const body = {
      rise: "Ticket activity usually picks up in 15 minutes.",
      ending: "Your parking time ends in 15 minutes.",
      ended: "Your parking time is up.",
    }[event];
    this.store.notify(
      event === "rise"
        ? body
        : (event === "ending" ? "15 minutes left on " : "Time’s up on ") +
            s.street,
    );
    // Keep the exact location off the lock screen.
    if (allowed) void this.browserReminder(s, body, "parking-" + event);
  }
  private async browserReminder(stay: Stay, body: string, tag: string) {
    const options = { body, tag, icon: "/icon-192.png", data: "parked" };
    try {
      const worker = await navigator.serviceWorker?.getRegistration();
      if (
        this.lifetime.signal.aborted ||
        !this.store.profile.remind ||
        this.stay?.id !== stay.id
      )
        return;
      if (worker?.active && worker.showNotification) {
        await worker.showNotification("CurbWatch", options);
      } else {
        const notification = new Notification("CurbWatch", options);
        notification.onclick = () => {
          notification.close();
          window.focus();
          if (!this.lifetime.signal.aborted) this.go("parked");
        };
      }
    } catch {
      // The in-app reminder still works if permission changes or the browser refuses delivery.
    }
  }
  @HostListener("window:beforeinstallprompt", ["$event"]) offer(e: Event) {
    e.preventDefault();
    this.install = e as typeof this.install;
  }
  @HostListener("window:online") reconnect() {
    this.online = true;
    void this.refreshCoverage();
    void this.resume();
  }
  @HostListener("window:offline") disconnect() {
    this.online = false;
    void this.refreshCoverage();
  }
  @HostListener("document:visibilitychange") async resume() {
    if (document.hidden) {
      this.garage?.stop();
      return;
    }
    if (!this.city) return;
    this.tick();
    await this.store.restore();
    if (!this.store.user || this.lifetime.signal.aborted) return;
    await this.expire();
    if (this.store.profile.remote && this.online)
      void this.store
        .schedule()
        .catch(() =>
          this.store.notify(
            "Could not update background reminders. Check Settings.",
          ),
        );
  }
  update() {
    navigator.serviceWorker.addEventListener(
      "controllerchange",
      () => location.reload(),
      { once: true },
    );
    this.worker?.postMessage("update");
  }
  @HostListener("window:hashchange") route() {
    if (!this.city) return;
    const [name, sub] = location.hash.slice(1).split("/");
    this.settings = name === "settings" ? sub || "home" : "";
    if (this.settings) return;
    if (["vehicles", "parked", "risk", "search"].includes(name) || !name)
      this.open((name || "risk") as Tab);
  }
  open(t: Tab) {
    if (t === "search" && this.tab !== "search") this.previous = this.tab;
    if (t !== "vehicles") {
      this.ticket = empty;
      this.ticketPin = undefined;
    }
    if (t !== "search") this.street = "";
    this.tab = t;
    if (this.size === "peek") this.resize("summary");
    if (t !== "risk") {
      this.follow = false;
      this.request++;
      this.waiting = false;
    }
    if (t === "parked" && this.stay) this.showCar();
    if (t === "risk" && this.block) this.map?.fly(this.block.center);
    this.scrollTop();
  }
  go(t: Tab) {
    this.settings = "";
    if (this.tab === t && t === "vehicles") this.garage?.home();
    if (t === "search") {
      this.search = "";
      this.street = "";
      this.pickSlot(this.date.day * 24 + this.date.hour);
    }
    this.open(t);
    if (location.hash !== "#" + t) history.pushState(null, "", "#" + t);
  }
  configure(page = "home") {
    this.garage?.stop();
    this.request++;
    this.waiting = false;
    this.follow = false;
    this.settings = page;
    history.pushState(null, "", "#settings/" + page);
  }
  closeSettings() {
    this.settings = "";
    history.replaceState(null, "", "#" + this.tab);
  }
  @HostListener("window:keydown.escape") back() {
    if (this.settings) this.closeSettings();
    else if (this.street) this.street = "";
    else if (this.tab === "search") this.go(this.previous);
    else if (this.tab === "vehicles" && this.garage?.page !== "list")
      this.garage?.home();
    else
      this.resize(
        this.size === "full"
          ? "summary"
          : this.size === "summary"
            ? "peek"
            : "summary",
      );
  }
  scrollTop() {
    document.querySelector(".sheet")?.scrollTo(0, 0);
  }
  resize(s: Size) {
    this.size = s;
    if (s !== "full") this.week = false;
    this.scrollTop();
  }
  dragStart(e: PointerEvent) {
    (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
    this.drag = { start: e.clientY, time: e.timeStamp };
  }
  dragMove(e: PointerEvent) {
    if (this.drag)
      this.offset = Math.max(-150, Math.min(150, e.clientY - this.drag.start));
  }
  dragEnd(e: PointerEvent) {
    if (!this.drag) return;
    const d = e.clientY - this.drag.start;
    this.offset = 0;
    this.drag = undefined;
    if (Math.abs(d) < 6) this.resize(this.size === "full" ? "summary" : "full");
    else if (Math.abs(d) > 25)
      this.resize(
        d > 0
          ? this.size === "full"
            ? "summary"
            : "peek"
          : this.size === "peek"
            ? "summary"
            : "full",
      );
  }
  chooseStreet(name: string) {
    this.street = name;
    this.scrollTop();
    const b = this.city.streets.get(name)?.[0];
    if (b) this.map?.fly(b.center);
  }
  pickSlot(i: number) {
    this.slot = i;
    this.busy = this.city.insight(i);
  }
  pick(b: Block, automatic = false) {
    if (!automatic) {
      this.follow = false;
      this.request++;
      this.waiting = false;
    }
    this.block = b;
    this.onBlock =
      this.accuracy <= 60 && !!this.pin && !!nearest(this.pin, [b], 120).length;
    this.week = false;
    this.slot = this.date.day * 24 + this.date.hour;
    this.options = [];
    if (!automatic && this.city && this.tab !== "risk") this.go("risk");
    this.map?.fly(b.center);
  }
  showSyracuse() {
    this.neighborhood = undefined;
    this.lastFix = undefined;
    this.nearby = false;
    this.coverage = "";
    this.truncated = false;
    this.city = this.offline;
    this.pick(
      this.offline.streets.get("Marshall St")?.find((b) => b.block === 100) ??
        this.offline.blocks[0],
    );
  }
  reset() {
    if (this.watch !== undefined) navigator.geolocation.clearWatch(this.watch);
    this.watch = undefined;
    this.pin = undefined;
    this.useNearby = false;
    this.store.profile.nearby = false;
    void this.store.saveProfile();
    this.showSyracuse();
    this.go("risk");
  }
  async area(point: Point, manual = true, stay?: Stay) {
    const id = ++this.request;
    this.waiting = true;
    this.coverage = "";
    try {
      const latitude = +point[1].toFixed(3),
        longitude = +point[0].toFixed(3);
      const data = await this.store.private<AreaResult>(
        "streets/nearby/",
        "POST",
        {
          latitude,
          longitude,
        },
      );
      if (id !== this.request || (stay && this.stay?.id !== stay.id)) return;
      if (!data.snapshot || !data.code || !data.revision) {
        this.coverage =
          "No coverage here. Choose a city or use offline Syracuse.";
        return;
      }
      this.nearby = true;
      this.city = new City(data.snapshot, data.code);
      // The initial 1 km search already covers smaller screens. A capped
      // result only guarantees streets up to its last (most distant) hit.
      const radius = data.truncated
        ? (nearest([longitude, latitude], this.city.blocks, 1100).at(-1)?.d ??
          0)
        : 1000;
      const span = radius / (112000 * Math.SQRT2);
      this.neighborhood = {
        base: this.city,
        revision: data.revision,
        loaded: {
          west: longitude - span,
          east: longitude + span,
          south: latitude - span,
          north: latitude + span,
        },
      };
      this.truncated = data.truncated;
      this.lastFix = point;
      this.lastQuery = Date.now();
      this.ticket = empty;
      this.street = "";
      if (manual) {
        this.follow = false;
        const closest =
          nearest(point, this.city.blocks, 2000)[0]?.b || this.city.blocks[0];
        if (stay) {
          this.block = this.stayBlock || closest;
          this.onBlock = false;
          this.showCar();
        } else this.pick(closest);
      } else this.position(point);
    } catch {
      if (id === this.request)
        this.coverage =
          "Nearby streets unavailable. Retry or explore offline Syracuse.";
    } finally {
      if (id === this.request) this.waiting = false;
    }
  }
  // Updating the visible streets is independent of choosing a nearby block.
  // A response must never move the camera or replace a newer selection.
  viewport(view?: { visible: Bounds; padded: Bounds }) {
    const area = this.neighborhood;
    if (!area) return;
    if (!view) {
      window.clearTimeout(this.viewTimer);
      this.viewTimer = undefined;
      area.pending = undefined;
      return;
    }
    // Wait for the camera to settle. Only reuse an already running request.
    if (!this.viewTimer && area.pending && contains(area.pending, view.visible))
      return;
    window.clearTimeout(this.viewTimer);
    const bounds = view.padded;
    area.pending = bounds;
    this.viewTimer = window.setTimeout(async () => {
      this.viewTimer = undefined;
      const current = () =>
        this.neighborhood === area && area.pending === bounds;
      if (!current()) return;
      const code = area.base.code;
      try {
        const results = await Promise.all(
          splitView(bounds).map((part) =>
            this.store.private<AreaResult>("streets/viewport/", "POST", {
              code,
              ...part,
            }),
          ),
        );
        if (!current()) return;
        const snapshots: Snapshot[] = [];
        for (const result of results) {
          if (!result.snapshot) continue;
          if (result.code !== code || result.revision !== area.revision) {
            this.store.notify(
              "Street data changed. Reopen the city to refresh the map.",
            );
            return;
          }
          snapshots.push(result.snapshot);
        }
        this.city = area.base.withViewport(snapshots, [
          this.block,
          this.stayBlock,
        ]);
        area.loaded = bounds;
        this.truncated = false;
      } catch {
        if (current())
          this.store.notify(
            "Couldn’t load more streets. Move the map to retry.",
          );
      } finally {
        if (current()) area.pending = undefined;
      }
    }, 180);
  }
  moved(p: Point) {
    if (this.tab !== "risk" || this.waiting) return;
    const code = cityAt(p);
    if (!code || !this.places.some(([id]) => id === code)) return;
    // Within this city the viewport refreshes without recentering. Only a
    // different city needs a new nearby search at its public center.
    if (code !== this.city.code) this.startCity(code);
  }
  setOverview(wide: boolean) {
    this.overview = wide;
    if (wide && this.map && this.map.zoom < streetZoom) {
      // A pending street lookup or GPS update must not undo a zoom out.
      this.request++;
      this.waiting = false;
      this.follow = false;
      this.coverage = "";
    }
  }
  locate(remote = this.useNearby || this.nearby) {
    if (!navigator.geolocation) {
      this.coverage = "Location is unavailable. Choose a street.";
      return;
    }
    if (
      remote &&
      !this.useNearby &&
      !confirm(
        "Nearby streets sends your location rounded to three decimal places to CurbWatch as you move. Use this mode until you choose offline Syracuse?",
      )
    )
      return;
    if (remote) {
      this.useNearby = true;
      this.store.profile.nearby = true;
      void this.store.saveProfile();
    }
    this.follow = true;
    this.coverage = "";
    this.go("risk");
    if (this.watch !== undefined) navigator.geolocation.clearWatch(this.watch);
    this.watch = navigator.geolocation.watchPosition(
      ({ coords: c }) => {
        this.pin = [c.longitude, c.latitude];
        this.accuracy = c.accuracy;
        if (!this.follow) {
          this.onBlock =
            !!this.block &&
            c.accuracy <= 60 &&
            !!nearest(this.pin, [this.block], 75).length;
          return;
        }
        if (remote && this.waiting) return;
        if (
          remote &&
          (!this.lastFix ||
            distance(this.lastFix, this.pin) >= 400 ||
            Date.now() - this.lastQuery >= 900000 ||
            !this.nearby)
        ) {
          void this.area(this.pin, false);
          return;
        }
        this.position(this.pin);
      },
      () => {
        this.follow = false;
        this.coverage =
          "Location unavailable. Select a street or allow location in browser settings.";
      },
      { enableHighAccuracy: true, maximumAge: 30000, timeout: 15000 },
    );
  }
  position(p: Point) {
    const { hits, confident } = match(p, this.accuracy, this.city.blocks);
    if (confident) this.pick(hits[0].b, true);
    else {
      this.options = hits.slice(0, 4);
      this.block = undefined;
      this.onBlock = false;
      this.coverage = hits.length
        ? ""
        : "No matching block. Choose a street or try Nearby streets.";
      if (hits.length) this.map?.fly(p);
    }
  }
  startCity(code: string) {
    if (this.settings) this.closeSettings();
    if (code === "nearby") return this.locate(true);
    if (this.overview || this.tab === "search") this.resize("summary");
    if (code === "offline") this.reset();
    else if (code === SYR) this.showSyracuse();
    else if (!this.online)
      this.coverage = "Connect to load streets in " + places[code].name + ".";
    else void this.area(places[code].point);
  }
  showCar() {
    const s = this.stay;
    if (s) {
      if (!this.map) {
        setTimeout(() => {
          if (this.stay?.id === s.id) this.map?.fly(s.point);
        });
        return;
      }
      if (this.size === "full" && innerWidth < 730) this.resize("summary");
      this.map?.fly(s.point);
    }
  }
  async changeStay(action: string) {
    if (this.pending || (action === "park" && this.stay)) return;
    this.pending = true;
    try {
      const old = this.stay,
        b = this.block,
        owner = this.store.user?.id;
      let s: Stay;
      const now = Date.now();
      this.now = now;
      if (action === "park" && b) {
        const gps =
          !!this.pin &&
          this.accuracy <= 60 &&
          nearest(this.pin, [b], 75).length > 0;
        s = {
          id: crypto.randomUUID(),
          current: true,
          code: this.city.code,
          block: b.id,
          key: b.key,
          street: b.name,
          detail: b.detail,
          point: gps ? this.pin! : b.center,
          gps,
          start: now,
          hours: this.hours,
        };
        if (!matchMedia("(prefers-reduced-motion: reduce)").matches)
          await new Promise((r) => setTimeout(r, 480));
      } else if (old) {
        s = { ...old };
        if (action === "leave") {
          s.current = false;
          s.left = now;
        }
        if (action === "extend") s.hours = Math.min(24, s.hours + 1);
        if (action === "restart") {
          s.id = crypto.randomUUID();
          s.start = now;
          s.owner = undefined;
          s.pending = false;
        }
      } else return;
      if (
        (action === "park" || action === "restart") &&
        owner === this.store.user?.id
      )
        s.owner = owner;
      const block = action === "park" ? b : this.stayBlock;
      if (block) s.rise = this.city.rise(block, now, end(s));
      await this.store.writeStay(s, action === "restart" ? old?.id : undefined);
      if (action === "leave") this.go("risk");
      else {
        this.showCar();
        if (action === "park" && !this.store.profile.remind)
          this.store.notify("Spot saved. Turn on reminders in Parked.");
      }
      if (this.store.profile.remote)
        void this.store
          .schedule()
          .catch(() =>
            this.store.notify(
              "Spot saved to your account. Reconnect to update scheduled reminders.",
            ),
          );
    } catch (e) {
      this.store.notify(message(e));
    } finally {
      this.pending = false;
    }
  }
  async reminders() {
    const p = this.store.profile;
    if (p.remind && p.remote) {
      try {
        await this.store.schedule(false);
      } catch {
        this.store.notify("Reconnect to cancel scheduled reminders.");
        return;
      }
    }
    p.remind = !p.remind;
    if (p.remind) void this.store.requestNotifications();
    await this.store.saveProfile();
  }
  placeTicket(address: string) {
    const place = locateTicket(this.offline, address);
    this.ticket = place?.blocks || empty;
    this.ticketPin = place?.pin;
    if (place) {
      if (this.city.code !== SYR) {
        this.neighborhood = undefined;
        this.city = this.offline;
        this.nearby = false;
      }
      this.resize("summary");
      this.map?.fly(place.pin || place.blocks[0].center);
    } else this.store.notify("No matching Syracuse location.");
  }
  shade(i: number) {
    if (this.tab === "search")
      return (this.insights?.grid[i] || 0) / (this.insights?.peak || 1);
    return this.block
      ? this.city.rate(this.block, Math.floor(i / 24), i % 24)?.fraction || 0
      : 0;
  }
}
