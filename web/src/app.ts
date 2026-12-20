import {
  Component,
  ViewChild,
  inject,
  isDevMode,
  HostListener,
  ChangeDetectionStrategy,
} from "@angular/core";
import { OfflineMaps } from "./offline-maps";
import { FormsModule } from "@angular/forms";
import { NgTemplateOutlet } from "@angular/common";
import { StreetMap } from "./map";
import { HourlyChart } from "./hourly-chart";
import {
  ActivityLayer,
  ActivityPaths,
  activityUpdate,
  Bounds,
  cityAt,
  registerCoverage,
  cityView,
  contains,
  MapView,
  sameWindow,
  splitView,
  streetZoom,
} from "./region.ts";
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
  MONTGOMERY,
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
import { Store, Stay, message, end, balances, reminderTimes } from "./store";
import { appRoute, Tab } from "./routes";
import { cityBucket, countBucket } from "./analytics";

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
  places = Object.entries(places);
  overview = false;
  syr = SYR;
  montgomery = MONTGOMERY;
  end = end;
  city!: City;
  offline!: City;
  private homeRevision = "";
  private updatePlaces() {
    for (const c of this.maps.catalog)
      registerCoverage(c.code, c.header.city, c.files);
    const available = new Set(this.maps.catalog.map((c) => c.code));
    this.places = Object.entries(places).filter(([code]) =>
      available.has(code),
    );
  }
  private async refreshRelease() {
    this.updatePlaces();
    const home = this.maps.installed[SYR];
    if (home && this.homeRevision !== home.revision) {
      const current = this.city;
      const next = await this.maps.snapshot(SYR);
      this.homeRevision = next.revision;
      this.offline = new City(next.snapshot);
      this.insights = this.offline.totals();
      if (current === this.city && current.code === SYR) {
        this.city = this.offline;
        this.block = this.city.blocks.find((b) => b.id === this.block?.id);
        this.pickSlot(this.slot);
      }
    }
    const region = this.neighborhood;
    if (
      region &&
      this.maps.installed[region.base.code] &&
      this.maps.installed[region.base.code].revision !== region.revision
    ) {
      const code = region.base.code;
      const point = this.block?.center || places[code].point;
      const next = await this.maps.snapshot(code, {
        west: point[0] - 0.021,
        east: point[0] + 0.021,
        south: point[1] - 0.017,
        north: point[1] + 0.017,
      });
      if (this.neighborhood !== region) return;
      this.city = new City(next.snapshot, code);
      this.block = this.city.blocks.find((b) => b.id === this.block?.id);
      this.neighborhood = { base: this.city, revision: next.revision };
    }
  }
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
    loaded?: Bounds;
  };
  activityLayer?: ActivityLayer;
  private pendingView?: MapView & { base?: City };
  private viewTimer?: number;
  private viewFrame = 0;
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
  maps = new OfflineMaps(this.store, this.lifetime.signal);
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
    return balances(this.store.cars).owed > 0;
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
    return this.city.blocks.find(
      (b) => b.id === s.block || (!s.key && s.block === b.name + "|" + b.block),
    );
  }
  get filtered() {
    const q = this.search.trim().toLowerCase();
    return (this.maps.names(this.city.code) ?? [...this.city.streets.keys()])
      .filter((n) => n.toLowerCase().includes(q))
      .sort()
      .slice(0, 250);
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
  stayTime(t: number) {
    return clock(
      t,
      this.stay?.code?.startsWith("us-co-")
        ? "America/Denver"
        : "America/New_York",
    );
  }
  async ngOnInit() {
    const started = performance.now();
    if (["#login", "#signup"].includes(location.hash))
      history.replaceState(null, "", location.pathname);
    const { signal } = this.lifetime;
    this.media.addEventListener("change", () => (this.now = Date.now()), {
      signal,
    });
    void this.store.findLegacy();
    try {
      await this.maps.open();
      this.updatePlaces();
      this.maps.changed = () => {
        void this.refreshRelease().catch(() =>
          this.store.notify("Reopen the city to refresh streets."),
        );
      };
      if (signal.aborted) return;
      if (this.places.some(([code]) => code === SYR)) {
        const home = await this.maps.snapshot(SYR);
        this.homeRevision = home.revision;
        this.offline = new City(home.snapshot);
        this.showSyracuse();
        this.insights = this.city.totals();
        this.pickSlot(this.date.day * 24 + this.date.hour);
      } else {
        const [code, place] = this.places[0];
        const [x, y] = place.point;
        const local = await this.maps.snapshot(code, {
          west: x - 0.021,
          east: x + 0.021,
          south: y - 0.017,
          north: y + 0.017,
        });
        this.city = new City(local.snapshot, code);
        this.offline = new City({ ...local.snapshot, streets: [] }, code);
        this.neighborhood = { base: this.city, revision: local.revision };
        this.nearby = true;
        this.block = this.city.blocks[0];
      }
      void this.maps.sync(this.city.code);
    } catch {
      if (!signal.aborted)
        this.store.events.operation("launch", started, "failed");
      this.failed = true;
      return;
    }
    await this.expire();
    if (signal.aborted) return;
    if (
      this.stay?.code &&
      this.stay.code !== SYR &&
      this.maps.installed[this.stay.code]
    ) {
      await this.area(this.stay.point, true, this.stay, false, this.stay.code);
    } else if (!this.stay) {
      let code: string | null = null;
      try {
        code = localStorage.getItem("cw-map-city-" + this.store.user?.id);
      } catch {}
      if (code && code !== SYR && this.maps.installed[code] && places[code])
        await this.area(places[code].point, true, undefined, false, code);
    }
    if (this.stay) {
      if (this.stayBlock) this.block = this.stayBlock;
      this.hours = durations.includes(this.stay.hours) ? this.stay.hours : 2;
    }
    if (this.stay && !location.hash) {
      this.tab = "parked";
      this.showCar();
    } else this.route();
    this.store.events.operation("launch", started);
    if (this.tab === "risk" && !this.settings) this.viewActivity();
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
      this.locate(true, false);
  }
  ngOnDestroy() {
    this.lifetime.abort();
    this.cancelView();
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
    if (!document.hidden && this.online && this.city)
      void this.maps.sync(this.city.code);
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
    if (s.owner === this.store.user?.id)
      this.store.events.reminder(event, "shown", "in_app");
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
    const kind = tag.slice(8);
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
          if (
            !this.lifetime.signal.aborted &&
            stay.owner === this.store.user?.id
          )
            this.store.events.reminder(kind, "opened", "local");
          if (!this.lifetime.signal.aborted) this.go("parked");
        };
      }
    } catch {
      // The in-app reminder still works if permission changes or the browser refuses delivery.
    }
  }
  @HostListener("window:appinstalled") installed() {
    this.store.events.record("pwa_installed");
  }
  @HostListener("window:beforeinstallprompt", ["$event"]) offer(e: Event) {
    e.preventDefault();
    this.install = e as typeof this.install;
  }
  @HostListener("window:online") reconnect() {
    this.online = true;
    void this.maps.reconnect().catch(() => this.store.notify("Could not refresh city coverage."));
    void this.resume();
  }
  @HostListener("window:offline") disconnect() {
    this.online = false;
  }
  @HostListener("document:visibilitychange") async resume() {
    if (document.hidden) {
      this.store.events.background();
      this.garage?.stop();
      return;
    }
    if (!this.city) return;
    this.tick();
    await this.store.restore();
    if (!this.store.user || this.lifetime.signal.aborted) return;
    this.store.events.foreground();
    void this.maps.sync(this.city.code);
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
    const route = appRoute(location.hash);
    if (!route) return;
    this.settings = route.settings || "";
    if (route.tab) this.open(route.tab);
  }
  open(t: Tab) {
    if (t === "vehicles" && this.tab !== "vehicles")
      this.store.events.record("vehicles_opened", { entry: "navigation" });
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
      this.searched = "";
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
  async chooseStreet(name: string) {
    const code = this.city.code;
    if (this.maps.installed[code] && code !== SYR) {
      try {
        const data = await this.maps.snapshot(code, name);
        if (this.city.code !== code || this.tab !== "search") return;
        this.city = this.city.withViewport(
          [data.snapshot],
          [this.block, this.stayBlock],
        );
      } catch {
        this.store.notify("Could not open that street. Check offline maps.");
        return;
      }
    }
    this.street = name;
    this.scrollTop();
    const b = this.city.streets.get(name)?.[0];
    if (b) this.map?.fly(b.center);
  }
  private searched = "";
  searchDone() {
    const query = this.search.trim();
    if (!query || query === this.searched) return;
    this.searched = query;
    this.store.events.record("street_search_completed", {
      city: cityBucket(this.city.code),
      matches: countBucket(this.filtered.length),
    });
  }
  toggleHistory() {
    this.week = !this.week;
    this.store.events.record("history_explored", {
      mode: this.week ? "weekday" : "hour",
    });
  }
  duration(hours: number) {
    if (this.hours === hours) return;
    this.hours = hours;
    this.store.events.record("duration_selected", { hours });
    this.viewActivity();
  }
  private rating(block: Block, hours: number) {
    const value = this.city.activity(block, this.now, hours);
    return block.weekdays
      ? "weekday"
      : !value
        ? "insufficient_data"
        : (["low", "moderate", "high"] as const)[value.level];
  }
  private viewActivity() {
    if (this.block && !this.overview && this.tab === "risk" && !this.settings) {
      this.store.events.view(
        this.follow && !this.useNearby ? "undisclosed" : this.city.code,
        this.block.id,
        this.hours,
        this.rating(this.block, this.hours),
        this.city === this.offline ? "bundled" : "network",
      );
    }
  }
  pickSlot(i: number) {
    this.slot = i;
    this.busy = this.city.insight(i);
  }
  pick(b: Block, automatic = false, observe = true) {
    const method = automatic ? "gps" : this.tab === "search" ? "search" : "map";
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
    if (observe) {
      this.store.events.record("street_selected", {
        city:
          automatic && !this.useNearby
            ? "undisclosed"
            : cityBucket(this.city.code),
        method,
      });
      this.viewActivity();
    }
    this.map?.fly(b.center);
  }
  showSyracuse(block?: Block, observe = !!block) {
    this.neighborhood = undefined;
    this.lastFix = undefined;
    this.nearby = false;
    this.coverage = "";
    this.truncated = false;
    this.city = this.offline;
    this.pick(
      block ??
        this.offline.streets.get("Marshall St")?.find((b) => b.block === 100) ??
        this.offline.blocks[0],
      false,
      observe,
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
  async area(
    point: Point,
    manual = true,
    stay?: Stay,
    observe = manual && !stay,
    selectedCode?: string,
  ) {
    const start = performance.now();
    const id = ++this.request;
    this.waiting = true;
    this.coverage = "";
    try {
      const latitude = +point[1].toFixed(3),
        longitude = +point[0].toFixed(3);
      const localCode = selectedCode ?? cityAt(point);
      const data =
        localCode && this.maps.installed[localCode]
          ? await this.maps.snapshot(localCode, {
              west: point[0] - 0.021,
              east: point[0] + 0.021,
              south: point[1] - 0.017,
              north: point[1] + 0.017,
            })
          : await this.store.private<AreaResult>("streets/nearby/", "POST", {
              latitude,
              longitude,
            });
      if (id !== this.request || (stay && this.stay?.id !== stay.id)) return;
      if (observe) this.store.events.operation("map_load", start);
      if (observe)
        this.store.events.record("coverage_checked", {
          city: cityBucket(data.code),
          result: data.snapshot ? "covered" : "unsupported",
        });
      if (!data.snapshot?.streets.length || !data.code || !data.revision) {
        this.coverage = "No coverage here. Choose a city.";
        return;
      }
      this.nearby = true;
      this.city = new City(data.snapshot, data.code);
      // Nearby chooses a block. Only a viewport response establishes coverage.
      this.neighborhood = {
        base: this.city,
        revision: data.revision,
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
        } else this.pick(closest, false, observe);
      } else this.position(point, observe);
    } catch {
      if (id === this.request && observe)
        this.store.events.record("coverage_checked", {
          city: "undisclosed",
          result: this.online ? "unavailable" : "offline",
        });
      if (id === this.request)
        this.coverage =
          "Nearby streets unavailable. Retry or choose a saved city.";
    } finally {
      if (id === this.request) this.waiting = false;
    }
  }
  private cancelView() {
    cancelAnimationFrame(this.viewFrame);
    window.clearTimeout(this.viewTimer);
    this.pendingView = undefined;
  }
  // Updating the visible streets is independent of choosing a nearby block.
  // A response must never move the camera or replace a newer selection.
  viewport(view?: MapView) {
    const area = this.neighborhood;
    if (!view || (!view.window && !area)) {
      this.cancelView();
      return;
    }
    const pending = this.pendingView;
    if (
      pending &&
      pending.base === area?.base &&
      sameWindow(pending.window, view.window) &&
      contains(pending.padded, view.visible)
    )
      return;
    this.cancelView();
    const bounds = view.padded;
    const request = { ...view, base: area?.base };
    this.pendingView = request;
    const load = async () => {
      const current = () =>
        this.neighborhood === area && this.pendingView === request;
      if (!current()) return;
      try {
        if (view.window) {
          if (!this.online) return;
          const { areas, reuse } = activityUpdate(
            bounds,
            view.window,
            this.activityLayer,
          );
          const parts = areas
            .flatMap((part) =>
              this.places.map(([code]) =>
                code === SYR ? undefined : cityView(code, part),
              ),
            )
            .filter((part) => part !== undefined);
          const results = await Promise.all(
            parts.map(async (part) => {
              const paths = await this.store.private<ActivityPaths>("streets/overview/", "POST", {
                ...part,
                ...view.window,
              });
              const release = this.maps.catalog.find((c) => c.code === part.code);
              return release?.header.version === 4
                ? { ...paths, streets: paths.unrated, unrated: "" }
                : paths;
            }),
          );
          if (current())
            this.activityLayer = new ActivityLayer(
              bounds,
              view.window,
              results,
              reuse,
            );
          return;
        }
        if (!area) return;
        const code = area.base.code;
        const results =
          this.maps.installed[code]?.revision === area.revision
            ? [await this.maps.snapshot(code, bounds)]
            : await Promise.all(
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
        if (current()) this.pendingView = undefined;
      }
    };
    // Do not count time spent painting a slow frame as settled camera time.
    this.viewFrame = requestAnimationFrame(() => {
      this.viewTimer = window.setTimeout(load, 180);
    });
  }
  explore(p: Point, observe = true) {
    const code = cityAt(p);
    if (!code || !this.places.some(([id]) => id === code)) return;
    if (code === SYR) {
      const hit = nearest(p, this.offline.blocks, 100)[0];
      if (hit) this.showSyracuse(hit.b, observe);
    } else if (this.online || this.maps.installed[code])
      void this.area(p, true, undefined, observe);
    else
      this.coverage = "Connect to load streets in " + places[code].name + ".";
  }
  moved(p: Point) {
    if (this.tab !== "risk" || this.waiting) return;
    const code = cityAt(p);
    if (code && code !== this.city.code) this.explore(p, false);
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
  locate(remote = this.useNearby || this.nearby, deliberate = true) {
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
    const prompt = navigator.permissions
      ?.query({ name: "geolocation" })
      .then((p) => p.state === "prompt")
      .catch(() => false);
    let requested = true;
    const permission = (result: string) => {
      if (!requested) return;
      requested = false;
      void prompt?.then((asked) => {
        if (asked && !this.lifetime.signal.aborted)
          this.store.events.record("permission_result", {
            permission: "location",
            result,
          });
      });
    };
    this.watch = navigator.geolocation.watchPosition(
      ({ coords: c }) => {
        permission("granted");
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
        const observe = deliberate;
        deliberate = false;
        if (
          remote &&
          (!this.lastFix ||
            distance(this.lastFix, this.pin) >= 400 ||
            Date.now() - this.lastQuery >= 900000 ||
            !this.nearby)
        ) {
          void this.area(this.pin, false, undefined, observe);
          return;
        }
        if (observe)
          this.store.events.record("coverage_checked", {
            city: remote ? cityBucket(this.city.code) : "undisclosed",
            result: match(this.pin, this.accuracy, this.city.blocks).hits.length
              ? "covered"
              : "unsupported",
          });
        this.position(this.pin, observe);
      },
      (error) => {
        permission(error.code === 1 ? "denied" : "unavailable");
        if (deliberate)
          this.store.events.record("coverage_checked", {
            city: "undisclosed",
            result: "unavailable",
          });
        deliberate = false;
        this.follow = false;
        this.coverage =
          "Location unavailable. Select a street or allow location in browser settings.";
      },
      { enableHighAccuracy: true, maximumAge: 30000, timeout: 15000 },
    );
  }
  position(p: Point, observe = false) {
    const { hits, confident } = match(p, this.accuracy, this.city.blocks);
    if (confident) this.pick(hits[0].b, true, observe);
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
    if (places[code])
      try {
        localStorage.setItem("cw-map-city-" + this.store.user?.id, code);
      } catch {}
    if (
      code === SYR ||
      code === "offline" ||
      (!this.online && code !== "nearby")
    )
      this.store.events.record("coverage_checked", {
        city: cityBucket(code === "offline" ? SYR : code),
        result: this.online ? "covered" : "offline",
      });
    if (this.settings) this.closeSettings();
    if (code === "nearby") return this.locate(true);
    if (this.overview || this.tab === "search") this.resize("summary");
    if (code === "offline" || code === SYR) {
      if (code === "offline") this.reset();
      else this.showSyracuse();
      this.viewActivity();
    } else if (!this.online && !this.maps.installed[code])
      this.coverage = "Connect to load streets in " + places[code].name + ".";
    else void this.area(places[code].point, true, undefined, true, code);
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
        if (!matchMedia("(prefers-reduced-motion: reduce)").matches) {
          const generation = this.store.generation;
          await new Promise((r) => setTimeout(r, 480));
          if (
            this.lifetime.signal.aborted ||
            generation !== this.store.generation
          )
            return;
        }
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
      const level = block ? this.rating(block, s.hours) : "unknown";
      await this.store.writeStay(s, action === "restart" ? old?.id : undefined);
      if (this.lifetime.signal.aborted) return;
      if (s.owner && s.owner === this.store.user?.id) {
        if (action === "park" || action === "restart")
          this.store.events.choice(
            this.follow && !this.useNearby ? "undisclosed" : s.code,
            s.block,
            s.hours,
            level,
            action === "park" ? "start" : "restart",
          );
        else
          this.store.events.followUp(action === "leave" ? "depart" : "extend");
      }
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
    this.store.events.preference("reminders", p.remind);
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
