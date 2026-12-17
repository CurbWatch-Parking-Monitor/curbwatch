import { Analytics } from "./analytics";
import { inject, Injectable } from "@angular/core";
import { HttpClient, HttpErrorResponse } from "@angular/common/http";
import { firstValueFrom } from "rxjs";
import { openDB } from "idb";
import { Point, hr } from "./risk.ts";

export const garageLimit = 5;
export const garageFull =
  "This garage holds five vehicles. Remove one from your garage to save another. Account monitoring is managed separately in Settings.";

export interface User {
  id: number;
  email: string;
  first_name: string;
  last_name: string;
}
export interface Stay {
  id: string;
  code: string;
  block: string;
  key?: string;
  street: string;
  detail: string;
  point: Point;
  gps: boolean;
  start: number;
  hours: number;
  left?: number;
  current: boolean;
  owner?: number;
  pending?: boolean;
  rise?: number;
}
export interface Ticket {
  ticket_number: string;
  issued_at?: string;
  issue_day?: string;
  issued_on?: string;
  status: string;
  status_id?: number | string | null;
  description: string;
  location_name?: string;
  balance_cents: number | null;
  fine_cents: number | null;
  surcharge_cents?: number;
  additional_fees_cents?: number;
  penalty_cents?: number;
  interest_cents?: number;
  paid_cents?: number;
  firstSeen?: number;
}
export interface Car {
  id?: string;
  revision?: number;
  license_type?: string;
  added?: number;
  plate: string;
  name: string;
  state: string;
  retryAt?: number;
  checked: number;
  success: number;
  error?: string;
  tickets: Ticket[];
}
export interface Profile {
  nearby?: boolean;
  name: string;
  email: string;
  avatar: string;
  plan: string;
  classic: boolean;
  theme: string;
  remind: boolean;
  remote: boolean;
}
export interface Enrolled {
  notifications_enabled: boolean;
  id: string;
  city: string;
  plate: string;
  state: string;
  license_type: string;
  failures: number;
  last_success: string | null;
  source_updated_at: string | null;
}
export type CityInfo = {
  code: string;
  name: string;
  ticket_checks: boolean;
  summary?: { ticket_only?: boolean; provider?: string; portal?: string };
};
export type AccountTicket = { vehicle: string; number: string; details: Ticket };
export type Page<T> = { results: T[]; next: string | null };
export type Inbox = {
  id: number;
  ticket: number;
  event: string;
  read_at: string | null;
  created_at: string;
};
export type History = {
  display?: {
    street?: string;
    detail?: string;
    block?: string;
    rise?: number;
    blockID?: number;
  };
  client_id: string;
  block_key: string;
  location_source: string;
  longitude: number;
  latitude: number;
  start: string;
  city: string;
  hours: number;
  left_at?: string;
};
export function end(s: Stay) {
  return s.start + s.hours * hr;
}
export function reminderTimes(s: Stay) {
  return {
    rise: (s.rise || 0) - 900000,
    ending: end(s) - 900000,
    ended: end(s),
  };
}
export function message(e: unknown): string {
  if (e instanceof HttpErrorResponse) {
    if (e.status === 0)
      return "No connection. Check your network and try again.";
    if (
      (e.status === 409 || e.status === 429) &&
      ["garage_capacity", "plate_capacity", "plate_add_limit"].includes(e.error?.code) &&
      typeof e.error?.detail === "string"
    )
      return e.error.detail;
    if (e.status === 429)
      return (
        "Too many checks. Try again in " +
        (e.headers.get("Retry-After") || 60) +
        " seconds."
      );
    if (e.status === 403)
      return "Could not confirm this request. Reload and try again.";
    if (e.error && typeof e.error === "object")
      return String(
        Object.values(e.error)[0] || "Unable to complete that request.",
      );
    return "Service unavailable. Try again later.";
  }
  return e instanceof Error ? e.message : "Unable to complete that request.";
}
function lastChecked(t: Ticket) {
  return Date.parse(t.issued_at || t.issue_day || t.issued_on || "") || 0;
}
export function merge(previous: Ticket[], fresh: Ticket[]) {
  const tickets = new Map(previous.map((t) => [t.ticket_number, t]));
  for (const t of fresh)
    tickets.set(t.ticket_number, {
      ...t,
      firstSeen: tickets.get(t.ticket_number)?.firstSeen || Date.now(),
    });
  return [...tickets.values()].sort((a, b) => lastChecked(b) - lastChecked(a));
}
// Syracuse keeps reporting a balance while a contest awaits a decision.
export function isAdjudicationPending(t: Ticket) {
  return t.status_id === 13 || t.status_id === "13";
}
export function balances(cars: Car[]) {
  let owed = 0;
  let pending = 0;
  for (const car of cars) {
    for (const ticket of car.tickets) {
      const cents = Math.max(0, ticket.balance_cents ?? 0);
      if (isAdjudicationPending(ticket)) pending += cents;
      else owed += cents;
    }
  }
  return { owed, pending };
}
export function isPaid(t: Ticket) {
  return t.status_id === 19 || t.status === "Paid in full";
}
export function paid(c: Car) {
  return c.tickets
    .filter(isPaid)
    .reduce(
      (a, t) =>
        a +
        (t.fine_cents || 0) +
        (t.surcharge_cents || 0) +
        (t.additional_fees_cents || 0),
      0,
    );
}
export const defaultProfile = (): Profile => ({
  name: "",
  email: "",
  avatar: "",
  plan: "",
  classic: false,
  theme: "system",
  remind: false,
  remote: false,
});

function openLocal(id: number) {
  // Never expose another driver's local garage or parking pins after sign-out.
  return openDB("curbwatch-pwa-" + id, 1, {
    upgrade(db) {
      for (const name of ["prefs", "stays", "cars"]) db.createObjectStore(name);
    },
  });
}

@Injectable({ providedIn: "root" })
export class Store {
  http = inject(HttpClient);
  // Use Angular's same-origin CSRF interceptor, independently of normal API
  // error handling. An analytics failure must never sign the driver out.
  events = new Analytics((owner, events) =>
    firstValueFrom(
      this.http.post(
        "/api/v1/web/analytics/events/",
        { events },
        {
          headers: { "X-CurbWatch-Owner": String(owner) },
          timeout: 15000,
        },
      ),
    ),
  );
  private seq = 0;
  private confirmed = defaultProfile();
  legacy?: { cars: Car[]; stays: Stay[]; profile?: Profile };
  loadError = "";
  channel =
    typeof BroadcastChannel === "function"
      ? new BroadcastChannel("cw-changes")
      : null;
  user?: User;
  expiresAt = 0;
  mapKey = "";
  pushKey = "";
  ticketPush = false;
  requestingNotifications = false;
  service = false;
  profile = defaultProfile();
  cars: Car[] = [];
  stays: Stay[] = [];
  note = "";
  noteId = 0;
  generation = 0;

  get current() {
    return this.stays.find((s) => s.current);
  }
  constructor() {
    this.channel?.addEventListener("message", async (e) => {
      if (e.data === "auth") {
        this.setUser();
        await this.restore();
      } else if (!this.user) return;
      else await this.loadAccount();
    });
  }
  notify(t: string) {
    this.note = t;
    clearTimeout(this.noteId);
    this.noteId = window.setTimeout(() => (this.note = ""), 6000);
  }
  async loadAccount() {
    const sequence = ++this.seq;
    const owner = this.user?.id;
    if (!owner) return;
    try {
      const data = await this.private<{
        profile: Partial<Profile>;
        cars: Car[];
        current: History | null;
      }>("account-data/");
      if (sequence !== this.seq || this.user?.id !== owner) return;
      this.loadError = "";
      this.cars = data.cars;
      this.profile = { ...defaultProfile(), ...data.profile };
      this.confirmed = { ...this.profile };
      const r = data.current;
      this.stays = r
        ? [
            {
              id: r.client_id,
              code: r.city,
              owner,
              block: r.display?.block || "",
              street: r.display?.street || r.city,
              key: r.block_key,
              detail: r.display?.detail || "",
              rise: r.display?.rise,
              point: [r.longitude, r.latitude],
              gps: r.location_source === "gps",
              start: Date.parse(r.start),
              hours: r.hours,
              current: true,
            },
          ]
        : [];
    } catch (e) {
      if (sequence === this.seq && this.user?.id === owner) {
        this.loadError = message(e);
        this.notify(this.loadError);
      }
    }
  }

  async findLegacy() {
    const owner = this.user?.id;
    if (!owner || !("indexedDB" in window)) return;
    try {
      if (
        indexedDB.databases &&
        !(await indexedDB.databases()).some(
          (d) => d.name === "curbwatch-pwa-" + owner,
        )
      )
        return;
      const db = await openLocal(owner);
      try {
        const [prefs, stays, cars] = await Promise.all([
          db.get("prefs", "profile"),
          db.getAll("stays"),
          db.getAll("cars"),
        ]);
        const nearby = localStorage.getItem("cw-nearby-" + owner) === "yes";
        if (
          this.user?.id === owner &&
          (prefs || stays.length || cars.length || nearby)
        )
          this.legacy = {
            profile:
              prefs || nearby
                ? { ...defaultProfile(), ...prefs, nearby }
                : undefined,
            stays,
            cars: cars.map((c: Car) => ({
              ...c,
              license_type: c.license_type || "PAS",
            })),
          };
      } finally {
        db.close();
      }
    } catch {
      this.notify("Could not check this browser for earlier records.");
    }
  }
  async importLegacy() {
    const old = this.legacy,
      owner = this.user?.id;
    if (!old || !owner) return;
    const db = await openLocal(owner);
    const guard = () => {
      if (owner !== this.user?.id || this.legacy !== old)
        throw Error("Account changed.");
    };
    try {
      for (const car of [...old.cars]) {
        guard();
        await this.enroll(car, true);
        guard();
        await db.delete("cars", car.plate);
        old.cars = old.cars.filter((c) => c !== car);
      }
      for (const stay of [...old.stays]) {
        guard();
        if (stay.owner && stay.owner !== owner)
          throw Error("Sign in as the original driver.");
        await this.writeStay({
          ...stay,
          owner,
          current:
            stay.current &&
            !stay.left &&
            (!this.current || this.current.id === stay.id),
        });
        guard();
        await db.delete("stays", stay.id);
        old.stays = old.stays.filter((s) => s !== stay);
      }
      guard();
      if (old.profile) {
        await this.private("account-data/", "PUT", old.profile);
        guard();
        await db.delete("prefs", "profile");
      }
      await db.delete("prefs", "sync-" + owner);
      localStorage.removeItem("cw-nearby-" + owner);
      guard();
      this.legacy = undefined;
      await this.loadAccount();
      this.notify("Import complete.");
    } finally {
      db.close();
    }
  }
  private profileWrites = Promise.resolve();
  async saveProfile() {
    const g = this.generation,
      values = { ...this.profile };
    let ok = false;
    this.profileWrites = this.profileWrites.then(async () => {
      if (g !== this.generation) return;
      try {
        if (this.loadError) throw Error("Reload your account before saving.");
        const changes = Object.fromEntries(
          Object.entries(values).filter(
            ([key, value]) => this.confirmed[key as keyof Profile] !== value,
          ),
        );
        await this.private("account-data/", "PUT", changes);
        this.confirmed = values;
        this.channel?.postMessage("data");
        ok = true;
      } catch (e) {
        if (g === this.generation) {
          this.profile = { ...this.confirmed };
          this.notify("Changes not saved. " + message(e));
        }
      }
    });
    await this.profileWrites;
    return ok;
  }
  async request<T>(
    path: string,
    method = "GET",
    body?: unknown,
    privateAction = false,
  ): Promise<T> {
    const g = this.generation;
    try {
      const headers: Record<string, string> = {};
      if (privateAction && this.user)
        headers["X-CurbWatch-Owner"] = String(this.user.id);
      const result = await firstValueFrom(
        this.http.request<T>(method, "/api/v1/web/" + path, {
          body,
          headers,
          timeout: 15000,
        }),
      );
      if (privateAction && g !== this.generation)
        throw Error("Account changed.");
      return result;
    } catch (e) {
      if (
        privateAction &&
        g === this.generation &&
        e instanceof HttpErrorResponse &&
        e.status === 401
      )
        this.setUser();
      throw e;
    }
  }
  private<T>(path: string, method = "GET", body?: unknown) {
    if (!this.user) throw Error("Sign in to continue.");
    return this.request<T>(path, method, body, true);
  }
  async ticketPage(id: string, page: number, previous: string[]) {
    const data = await this.private<Page<AccountTicket> & { count: number }>(
      "tickets/?vehicle=" + encodeURIComponent(id) + "&page=" + page,
    );
    // The worker may change the ordering between pages. Never report a
    // complete history if a row was repeated, omitted or belongs elsewhere.
    const seen = new Set(previous);
    const invalid = "Couldn’t verify the ticket history. Refresh and try again.";
    for (const row of data.results) {
      if (row.vehicle !== id || !row.number || seen.has(row.number) ||
          (row.details.ticket_number && row.details.ticket_number !== row.number))
        throw Error(invalid);
      seen.add(row.number);
    }
    if (!Number.isSafeInteger(data.count) ||
        (data.next ? !data.results.length || seen.size >= data.count : seen.size !== data.count))
      throw Error(invalid);
    return data;
  }
  async pages<T>(path: string) {
    const rows: T[] = [];
    for (let p = 1; ; p++) {
      const data = await this.private<Page<T>>(
        path + (path.includes("?") ? "&" : "?") + "page=" + p,
      );
      rows.push(...data.results);
      if (!data.next) return rows;
    }
  }
  setUser(user?: User, expiresAt = 0) {
    if (user?.id !== this.user?.id) {
      this.generation++;
      this.seq++;
      this.legacy = undefined;
      this.confirmed = defaultProfile();
      this.loadError = "";
      this.stays = [];
      this.cars = [];
      this.profile = defaultProfile();
      this.note = "";

      this.ticketPush = false;
    }
    this.expiresAt = expiresAt;
    if (!user) this.mapKey = "";
    this.user = user;
    this.events.account(user?.id);
  }
  async restore() {
    const g = this.generation;
    try {
      const b = await this.request<{
        user: User | null;
        expires_at?: string;
        map_key?: string;
        push_key: string;
        ticket_push: boolean;
      }>("bootstrap/");
      if (g !== this.generation) return;
      this.service = true;
      this.pushKey = b.push_key;
      if (this.user && b.user && b.user.id !== this.user.id) {
        this.setUser();
        location.reload();
        return;
      }
      const expiresAt = b.expires_at ? Date.parse(b.expires_at) : Infinity;
      this.setUser(
        b.user && expiresAt > Date.now() ? b.user : undefined,
        expiresAt,
      );
      this.mapKey = this.user ? b.map_key || "" : "";
      this.ticketPush = b.ticket_push;
    } catch {
      if (g === this.generation) this.service = false;
      return;
    }
    if (this.user) {
      await this.loadAccount();
    }
  }
  async auth(mode: string, body: object) {
    if (!this.service) await this.restore();
    if (!this.service)
      throw Error(
        "Could not reach CurbWatch. Check your connection and try again.",
      );
    if (["password-change", "logout"].includes(mode) && !this.user)
      throw Error("Sign in to continue.");
    const result = await this.request<{ user: User }>(
      "auth/" + mode + "/",
      "POST",
      body,
      mode === "password-change" || mode === "logout",
    );
    if (mode === "login" || mode === "signup") {
      // Only open the app once a new request confirms the browser kept the cookie.
      await this.restore();
      if (!this.user || this.user.id !== result?.user?.id)
        throw Error(
          "Could not verify your session. Check your connection and allow cookies, then log in.",
        );
    } else if (
      ["password-change", "logout", "password-reset/confirm"].includes(mode)
    ) {
      if (mode !== "password-reset/confirm")
        history.replaceState(null, "", "#login");
      this.setUser();
      if (mode === "password-change")
        this.notify("Password changed. Log in again.");
    }
    if (mode !== "password-reset") this.channel?.postMessage("auth");
  }
  async writeStay(s: Stay, restarting?: string) {
    const owner = this.user?.id;
    if (!owner || s.owner !== owner) throw Error("Account changed.");
    const started = performance.now();
    await this.private("parking/", "POST", {
      owner,
      client_id: s.id,
      city: s.code,
      block_key: s.key || undefined,
      latitude: s.point[1],
      longitude: s.point[0],
      location_source: s.gps ? "gps" : "blockCenter",
      consent: true,
      start: new Date(s.start).toISOString(),
      hours: s.hours,
      extend: true,
      left_at: s.left ? new Date(s.left).toISOString() : undefined,
      current: s.current,
      replaces: restarting,
      display: {
        street: s.street,
        detail: s.detail,
        block: s.block,
        rise: s.rise,
      },
    }).then(() => {
      this.events.operation("parking_sync",started);
    }, (error) => {
      if (this.user?.id === owner) this.events.operation("parking_sync",started,navigator.onLine?"failed":"offline");
      throw error;
    });
    this.seq++;
    if (s.current) this.stays = [s];
    else if (s.id === this.current?.id) this.stays = [];
    this.channel?.postMessage("data");
  }
  async enroll(car: Car, importing = false, notifications_enabled?: boolean) {
    const result = await this.private<Enrolled[]>("vehicles/garage/", "POST", {
      importing,
      notifications_enabled,
      plate: car.plate,
      state: car.state,
      license_type: car.license_type,
      confirmed: true,
      car,
    });
    if (
      !result.length ||
      result.some((row) => row.plate !== car.plate || row.state !== car.state)
    )
      throw Error("Could not verify monitoring. Retry the save.");
    await this.loadAccount();
    const saved = this.cars.find(
      (c) => c.plate === car.plate && c.state === car.state,
    );
    if (!saved?.id || this.loadError)
      throw Error("Could not verify the saved vehicle. Reload your account.");
    this.channel?.postMessage("data");
    return { saved, registrations: result };
  }
  async garage(plate: string, car: Car | undefined, expected: Car) {
    if (!expected.id || !expected.revision || !this.cars.includes(expected))
      throw Error("Vehicle changed. Reopen Vehicles.");
    const path = "garage-cars/" + expected.id + "/";
    if (car) {
      const saved = await this.private<Car>(path, "PUT", car);
      this.cars = this.cars.map((c) => (c.plate === plate ? saved : c));
    } else {
      await this.private(path + "?revision=" + expected.revision, "DELETE");
      this.cars = this.cars.filter((c) => c.plate !== plate);
    }
    this.seq++;
    this.channel?.postMessage("data");
  }
  get notificationPermission() {
    return window.isSecureContext &&
      typeof window.Notification?.requestPermission === "function"
      ? Notification.permission
      : "unavailable";
  }
  async requestNotifications() {
    if (
      this.notificationPermission !== "default" ||
      this.requestingNotifications
    )
      return;
    this.requestingNotifications = true;
    try {
      const generation = this.generation;
      const result = await Notification.requestPermission();
      if (generation === this.generation)
        this.events.record("permission_result", {
          permission: "notifications",
          result: result === "default" ? "dismissed" : result,
        });
    } catch {
      this.notify(
        "Couldn’t request permission. Check your browser’s site settings.",
      );
    } finally {
      this.requestingNotifications = false;
    }
  }
  get supportsPush() {
    return (
      !!this.pushKey && "serviceWorker" in navigator && "PushManager" in window
    );
  }
  async subscription(interactive = true) {
    if (!this.supportsPush)
      throw Error(
        "Web Push is unavailable. On iPhone or iPad, add CurbWatch to the Home Screen first.",
      );
    const reg = await navigator.serviceWorker.getRegistration();
    if (!reg?.active)
      throw Error("Reload after CurbWatch finishes installing.");
    const existing = await reg.pushManager.getSubscription();
    if (existing) return existing;
    if (!interactive)
      throw Error("Enable background alerts again to register this browser.");
    return reg.pushManager.subscribe({
      userVisibleOnly: true,
      applicationServerKey: this.pushKey,
    });
  }
  async togglePush() {
    if (this.ticketPush) await this.private("push/", "DELETE");
    else
      await this.private("push/", "PUT", (await this.subscription()).toJSON());
    this.ticketPush = !this.ticketPush;
    this.events.preference("ticket_push", this.ticketPush);
  }
  async schedule(enabled = this.profile.remote) {
    if (!enabled && !this.profile.remote) return;
    const sub = enabled
      ? await this.subscription(!this.profile.remote)
      : await (
          await navigator.serviceWorker?.getRegistration()
        )?.pushManager.getSubscription();
    if (!sub) {
      this.profile.remote = false;
      await this.saveProfile();
      return;
    }
    const events: Record<string, string> = {};
    const s = this.current;
    if (enabled && s && this.profile.remind) {
      for (const [key, stamp] of Object.entries(reminderTimes(s))) {
        if (stamp > Date.now()) events[key] = new Date(stamp).toISOString();
      }
    }
    await this.private("reminders/", "PUT", {
      subscription: sub.toJSON(),
      events,
    });
    if (this.profile.remote !== enabled) this.events.preference("background_alerts",enabled);
    this.profile.remote = enabled;
    await this.saveProfile();
  }
}
