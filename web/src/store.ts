import { inject, Injectable } from "@angular/core";
import { HttpClient, HttpErrorResponse } from "@angular/common/http";
import { firstValueFrom } from "rxjs";
import { openDB } from "idb";
import { Point, hr } from "./risk.ts";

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
  status_id?: number;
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
  plate: string;
  name: string;
  state: string;
  checked: number;
  success: number;
  error?: string;
  tickets: Ticket[];
}
export interface Profile {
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
  id: string;
  city: string;
  plate: string;
  state: string;
  license_type: string;
  failures: number;
  last_success: string | null;
  source_updated_at: string | null;
}
export type CityInfo = { code: string; name: string; ticket_checks: boolean };
export type Page<T> = { results: T[]; next: string | null };
export type Inbox = {
  id: number;
  ticket: number;
  event: string;
  read_at: string | null;
  created_at: string;
};
export type History = {
  start: string;
  city: string;
  hours: number;
  left_at?: string;
};
export function end(s: Stay) {
  return s.start + s.hours * hr;
}
export function message(e: unknown): string {
  if (e instanceof HttpErrorResponse) {
    if (e.status === 0)
      return "No connection. Check your network and try again.";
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
export function owed(c: Car) {
  return c.tickets.reduce((a, t) => a + Math.max(0, t.balance_cents ?? 0), 0);
}
export function paid(c: Car) {
  return c.tickets
    .filter((t) => t.status_id === 19 || t.status === "Paid in full")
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
  private local?: ReturnType<typeof openLocal>;
  get db() {
    if (!this.user) throw Error("Sign in to continue.");
    return (this.local ??= openLocal(this.user.id));
  }
  get nearbyKey() {
    return "cw-nearby-" + this.user?.id;
  }
  channel =
    typeof BroadcastChannel === "function"
      ? new BroadcastChannel("cw-changes")
      : null;
  user?: User;
  expiresAt = 0;
  pushKey = "";
  ticketPush = false;
  syncing = false;
  syncError = "";
  saving = false;
  service = false;
  profile = defaultProfile();
  cars: Car[] = [];
  stays: Stay[] = [];
  note = "";
  noteId = 0;
  generation = 0;
  syncAgain = false;
  get current() {
    return this.stays.find((s) => s.current);
  }
  constructor() {
    this.channel?.addEventListener("message", async (e) => {
      if (e.data === "auth") {
        this.setUser();
        await this.restore();
      } else if (!this.user) return;
      else if (e.data === "consent") await this.restore();
      else if (e.data === "clear") location.reload();
      else await this.readLocal();
    });
  }
  notify(t: string) {
    this.note = t;
    clearTimeout(this.noteId);
    this.noteId = window.setTimeout(() => (this.note = ""), 6000);
  }
  async readLocal() {
    const generation = this.generation;
    const db = await this.db;
    const [prefs, stays, cars] = await Promise.all([
      db.get("prefs", "profile"),
      db.getAll("stays"),
      db.getAll("cars"),
    ]);
    if (generation !== this.generation) return;
    this.profile = prefs || defaultProfile();
    this.stays = stays.sort((a, b) => b.start - a.start);
    this.cars = cars;
  }
  async saveProfile() {
    try {
      await (await this.db).put("prefs", this.profile, "profile");
      this.channel?.postMessage("data");
    } catch {
      this.notify(
        "Could not save your preferences. Check available browser storage.",
      );
    }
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
          timeout: path === "lookup/" ? 60000 : 15000,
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
      void this.local?.then((db) => db.close()).catch(() => {});
      this.local = undefined;
      this.stays = [];
      this.cars = [];
      this.profile = defaultProfile();
      this.note = "";
      this.saving = false;
      this.ticketPush = false;
      this.syncError = "";
    }
    this.expiresAt = expiresAt;
    this.user = user;
  }
  async restore() {
    const g = this.generation;
    try {
      const b = await this.request<{
        user: User | null;
        expires_at?: string;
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
      this.ticketPush = b.ticket_push;
    } catch {
      if (g === this.generation) this.service = false;
      return;
    }
    if (this.user) {
      const id = this.user.id;
      const saving = await this.db
        .then((db) => db.get("prefs", "sync-" + id))
        .catch(() => false);
      if (this.user?.id !== id) return;
      this.saving = !!saving;
      void this.sync();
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
  async consent(enable: boolean) {
    if (!this.user) return;
    const id = this.user.id,
      generation = this.generation;
    await (await this.db).put("prefs", enable, "sync-" + id);
    if (generation !== this.generation) return;
    this.saving = enable;
    this.channel?.postMessage("consent");
    if (enable) void this.sync();
  }
  async writeStay(s: Stay, restarting?: string) {
    const db = await this.db,
      tx = db.transaction("stays", "readwrite");
    const active = (await tx.store.getAll()).find((v: Stay) => v.current) as
      Stay | undefined;
    const old = (await tx.store.get(s.id)) as Stay | undefined;
    // Only an explicit restart may replace a different active timer.
    if (
      (restarting && restarting !== active?.id) ||
      (active && active.id !== s.id && active.id !== restarting)
    ) {
      await tx.done;
      throw Error("Your parking spot changed in another tab.");
    }
    if (
      (old && (!old.current || s.hours < old.hours)) ||
      (!old && !s.current)
    ) {
      await tx.done;
      throw Error("This stay has already changed.");
    }
    if (active && restarting)
      await tx.store.put({ ...active, current: false }, active.id);
    if (s.owner && !s.left && !s.current) s.pending = old?.pending;
    else if (s.owner) s.pending = true;
    await tx.store.put(s, s.id);
    await tx.done;
    await this.readLocal();
    this.channel?.postMessage("data");
    if (navigator.storage?.persist)
      void navigator.storage.persist().catch(() => {});
    void this.sync();
  }
  async sync() {
    if (!this.user || !this.saving) return;
    if (this.syncing) {
      this.syncAgain = true;
      return;
    }
    this.syncing = true;
    this.syncError = "";
    const owner = this.user.id;
    try {
      const db = await this.db;
      while (
        this.saving &&
        this.user?.id === owner &&
        (await db.get("prefs", "sync-" + owner))
      ) {
        const s = ((await db.getAll("stays")) as Stay[])
          .filter((t) => t.owner === owner && t.pending)
          .sort((a, b) => a.start - b.start)[0];
        if (!s || !this.saving || this.user?.id !== owner) break;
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
        });
        const tx = db.transaction("stays", "readwrite"),
          latest = await tx.store.get(s.id);
        if (latest && latest.hours === s.hours && latest.left === s.left)
          await tx.store.put({ ...latest, pending: false }, s.id);
        await tx.done;
      }
    } catch (e) {
      if (this.user?.id === owner) this.syncError = message(e);
    } finally {
      this.syncing = false;
      if (this.syncAgain) {
        this.syncAgain = false;
        void this.sync();
      }
    }
  }
  async garage(plate: string, car?: Car, expected?: Car) {
    const generation = this.generation;
    const db = await this.db,
      tx = db.transaction("cars", "readwrite");
    const current = await tx.store.get(plate);
    if (JSON.stringify(current) !== JSON.stringify(expected)) {
      await tx.done;
      throw Error(
        "Vehicle changed. Reopen Vehicles to see its current details.",
      );
    }
    if (car) await tx.store.put(car, plate);
    else await tx.store.delete(plate);
    await tx.done;
    const cars = await db.getAll("cars");
    if (generation !== this.generation) return;
    this.cars = cars;
    this.channel?.postMessage("data");
  }
  async clearLocal() {
    const db = await this.db;
    const tx = db.transaction(["prefs", "stays", "cars"], "readwrite");
    for (const name of ["prefs", "stays", "cars"])
      await tx.objectStore(name).clear();
    await tx.done;
    try {
      localStorage.removeItem(this.nearbyKey);
    } catch {}
    this.channel?.postMessage("consent");
    this.saving = false;
    await this.readLocal();
    this.channel?.postMessage("clear");
  }
  async subscription(interactive = true) {
    if (
      !this.pushKey ||
      !("serviceWorker" in navigator) ||
      !("PushManager" in window)
    )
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
      for (const [key, stamp] of Object.entries({
        ending: end(s) - 900000,
        ended: end(s),
        rise: (s.rise || 0) - 900000,
      })) {
        if (stamp > Date.now()) events[key] = new Date(stamp).toISOString();
      }
    }
    await this.private("reminders/", "PUT", {
      subscription: sub.toJSON(),
      events,
    });
    this.profile.remote = enabled;
    await this.saveProfile();
  }
}
