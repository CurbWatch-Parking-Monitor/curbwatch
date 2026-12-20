// Closed, first-party observations. Never pass a form, model, URL or error as event data.
import { BOULDER, BUFFALO, DC, DENVER, MONTGOMERY, NYC, SPRINGS, SYR } from "./risk.ts";

// The map catalog grows independently of the closed analytics schema.
const eventCities = new Set<string>([BOULDER, BUFFALO, DC, DENVER, MONTGOMERY, NYC, SPRINGS, SYR]);

type Level =
  "low" | "moderate" | "high" | "insufficient_data" | "weekday" | "unknown";
type Fields = Record<string, string | number | boolean>;
type ClientEvent = {
  event_name: string;
  event_version: 1;
  event_id: string;
  session_id: string;
  sequence: number;
  occurred_at: string;
  surface: "web" | "pwa";
  event_data: Fields;
};
type Send = (owner: number, events: ClientEvent[]) => Promise<unknown>;
const day = 86400000;
export function countBucket(n: number) {
  return ["zero", "one", "two"][n] ?? (n <= 5 ? "three_to_five" : "six_plus");
}
export function delayBucket(ms?: number) {
  if (ms === undefined || ms < 0) return "unknown";
  const mins = ms / 60000;
  return mins < 5
    ? "under_5m"
    : mins < 30
      ? "5_to_29m"
      : mins < 60
        ? "30_to_59m"
        : mins < 1440
          ? "1_to_23h"
          : "24h_plus";
}
export function cityBucket(code?: string | null) {
  return code && eventCities.has(code) ? code : "undisclosed";
}

function environment(entry: string) {
  // Reduce the browser string locally to a family and major version.
  const ua = navigator.userAgent;
  const [, family, major] =
    ua
      .match(/(Edg|Firefox|FxiOS|CriOS|Chrome|Version)\/(\d+)/g)
      ?.at(-1)
      ?.match(/(\w+)\/(\d+)/) ?? [];
  const browser =
    (
      {
        Edg: "edge",
        Firefox: "firefox",
        FxiOS: "firefox",
        CriOS: "chrome",
        Chrome: "chrome",
        Version: "safari",
      } as Record<string, string>
    )[family] || "other";
  const os = /iPad/.test(ua)
    ? "ipados"
    : /iPhone/.test(ua)
      ? "ios"
      : /Android/.test(ua)
        ? "android"
        : /Windows/.test(ua)
          ? "windows"
          : /Mac OS/.test(ua)
            ? "macos"
            : /Linux/.test(ua)
              ? "linux"
              : "other";
  const osMajor = ua.match(/(?:OS |Android |Windows NT |Mac OS X )(\d+)/)?.[1];
  return {
    entry,
    app_version: "unknown",
    os,
    os_major: Math.min(99, Number(osMajor) || 0),
    browser,
    browser_major: Math.min(999, Number(major) || 0),
    device:
      os === "ios"
        ? "iphone"
        : os === "ipados"
          ? "ipad"
          : os === "android"
            ? /Mobile/.test(ua)
              ? "other_phone"
              : "other_tablet"
            : "desktop",
    display:
      innerWidth < 730 ? "compact" : innerWidth < 1100 ? "medium" : "wide",
  };
}

export class Analytics {
  private queue: ClientEvent[] = [];
  private id = "";
  private seq = 0;
  private started = 0;
  private last = 0;
  private timer?: number;
  private sending = false;
  private retryAt = 0;
  private failures = 0;
  private owner?: number;
  private generation = 0;
  private send: Send;
  private surface: ClientEvent["surface"] = "web";
  private alertAt = 0;
  private reminderAt = 0;
  private first?: { key: string; level: Level; plan: string };
  private seen = new Set<string>();
  constructor(send: Send) {
    this.send = send;
  }

  private get storageKey() {
    return "cw-events-v1-" + this.owner;
  }
  account(owner?: number) {
    if (this.owner === owner) return;
    this.clear();
    this.owner = owner;
    if (!owner || !globalThis.crypto?.randomUUID) {
      this.owner = undefined;
      return;
    }
    try {
      this.surface =
        matchMedia("(display-mode: standalone)").matches ||
        (navigator as Navigator & { standalone?: boolean }).standalone
          ? "pwa"
          : "web";
      const saved = JSON.parse(sessionStorage.getItem(this.storageKey) || "[]");
      if (Array.isArray(saved))
        this.queue = saved
          .filter(
            (e) =>
              e?.surface === this.surface &&
              Date.parse(e.occurred_at) > Date.now() - 7 * day,
          )
          .slice(-249);
    } catch {
      /* Memory only when tab storage is unavailable. */
    }
    if (!document.hidden)
      this.begin(
        location.hash && !["#login", "#signup"].includes(location.hash)
          ? "deep_link"
          : "launch",
      );
  }
  clear() {
    clearTimeout(this.timer);
    this.timer = undefined;
    if (this.owner)
      try {
        sessionStorage.removeItem(this.storageKey);
      } catch {}
    this.owner = undefined;
    this.generation++;
    this.queue = [];
    this.id = "";
    this.sending = false;
    this.alertAt = this.reminderAt = this.retryAt = this.failures = 0;
    this.seen.clear();
    this.first = undefined;
  }
  private begin(entry: string) {
    if (!this.owner) return;
    this.id = crypto.randomUUID();
    this.seq = 0;
    this.started = Date.now();
    this.seen.clear();
    this.first = undefined;
    this.append("session_started", environment(entry));
  }
  foreground() {
    if (!this.id && this.owner) this.begin("resume");
    void this.flush();
  }
  background() {
    if (this.id)
      this.append("session_ended", {
        foreground_minutes: Math.max(
          0,
          Math.min(240, Math.floor((Date.now() - this.started) / 60000)),
        ),
      });
    this.id = "";
    // WebKit blocks fetch during page teardown. The end event is already
    // persisted, so let an ordinary tab switch flush on a later task.
    clearTimeout(this.timer);
    this.timer = undefined;
    this.schedule(1000);
  }
  record(name: string, data: Fields = {}) {
    if (!this.owner || document.hidden) return;
    if (
      !this.id ||
      this.seq >= 65534 ||
      Date.now() - this.last >= 1800000 ||
      Date.now() - this.started >= 4 * 3600000
    )
      this.begin("resume");
    this.append(name, data);
  }
  private append(name: string, data: Fields) {
    this.last = Date.now();
    this.queue.push({
      event_id: crypto.randomUUID(),
      session_id: this.id,
      sequence: ++this.seq,
      occurred_at: new Date(Math.floor(this.last / 60000) * 60000)
        .toISOString()
        .replace(".000Z", "Z"),
      surface: this.surface,
      event_version: 1,
      event_name: name,
      event_data: data,
    });
    if (this.queue.length > 250) {
      const sample = this.queue.findIndex(
        (e) => e.event_name === "operation_finished",
      );
      this.queue.splice(Math.max(0, sample), 1);
    }
    this.persist();
    this.schedule(this.queue.length >= 10 ? 0 : 30000);
  }
  private persist() {
    try {
      sessionStorage.setItem(this.storageKey, JSON.stringify(this.queue));
    } catch {}
  }
  private schedule(ms: number) {
    if (this.sending || !this.queue.length || !this.owner) return;
    if (this.timer !== undefined && ms > 0) return;
    clearTimeout(this.timer);
    this.timer = window.setTimeout(
      () => {
        this.timer = undefined;
        void this.flush();
      },
      Math.max(ms, this.retryAt - Date.now()),
    );
  }
  async flush() {
    if (this.sending || !this.owner || !this.queue.length || !navigator.onLine)
      return;
    if (Date.now() < this.retryAt) {
      this.schedule(0);
      return;
    }
    this.queue = this.queue.filter(
      (e) => Date.parse(e.occurred_at) > Date.now() - 7 * day,
    );
    if (!this.queue.length) {
      this.persist();
      return;
    }
    this.sending = true;
    const batch = this.queue.slice(0, 25),
      g = this.generation;
    let drop = batch;
    try {
      await this.send(this.owner, batch);
      if (g !== this.generation) return;
      this.failures = this.retryAt = 0;
    } catch (error) {
      if (g !== this.generation) return;
      const e = error as {
        status?: number;
        error?: { index?: number };
        headers?: { get: (k: string) => string | null };
      };
      if (e.status === 401 || e.status === 403) {
        this.clear();
        return;
      }
      if (!e.status || e.status === 429 || e.status >= 500) {
        drop = [];
        const seconds =
          Number(e.headers?.get("Retry-After")) ||
          Math.min(300, 2 ** ++this.failures);
        this.retryAt = Date.now() + seconds * 1000 + Math.random() * 1000;
      } else if (typeof e.error?.index === "number" && batch[e.error.index]) {
        drop = [batch[e.error.index]];
      }
    } finally {
      if (g === this.generation) {
        this.queue = this.queue.filter((e) => !drop.includes(e));
        this.sending = false;
        this.persist();
        this.schedule(0);
      }
    }
  }
  operation(operation: string, start: number, result = "success") {
    const ms = performance.now() - start;
    this.record("operation_finished", {
      operation,
      result,
      latency:
        ms < 250
          ? "under_250ms"
          : ms < 1000
            ? "250_to_999ms"
            : ms < 3000
              ? "1_to_2s"
              : ms < 10000
                ? "3_to_9s"
                : "10s_plus",
    });
  }
  view(code: string, key: string, hours: number, level: Level, source: string) {
    if (!this.owner || document.hidden) return;
    this.record("activity_viewed", { city: cityBucket(code), level, source });
    const plan = code + "/" + hours;
    if (this.first?.plan !== plan) {
      this.first = { plan, key, level };
      this.seen.clear();
    }
    this.seen.add(key);
  }
  choice(
    code: string,
    key: string,
    hours: number,
    level: Level,
    action: string,
  ) {
    const first =
      this.first?.plan === code + "/" + hours &&
      Date.now() - this.last < 1800000
        ? this.first
        : undefined;
    const alternatives = first
      ? this.seen.size - Number(this.seen.has(key))
      : 0;
    const comparison = !first
      ? "unknown"
      : first.level !== "high"
        ? "other"
        : level === "high"
          ? "high_to_high"
          : first.key !== key && (level === "low" || level === "moderate")
            ? "high_to_lower"
            : "unknown";
    this.record("parking_choice", {
      level,
      action,
      alternatives: countBucket(alternatives),
      comparison,
    });
    this.first = undefined;
    this.seen.clear();
    this.reminderAt = 0;
  }
  ticket() {
    this.record("ticket_opened", {
      entry: "history",
      since_alert: delayBucket(
        this.alertAt ? Date.now() - this.alertAt : undefined,
      ),
    });
  }
  alert(channel: "inbox" | "web_push", age?: number) {
    this.alertAt = Date.now();
    this.record("alert_opened", { channel, delay: delayBucket(age) });
  }
  reminder(kind: string, phase: string, channel: string) {
    if (!["rise", "ending", "ended"].includes(kind)) return;
    if (phase === "opened") this.reminderAt = Date.now();
    this.record("reminder_observed", { kind, phase, channel });
  }
  followUp(action: string) {
    if (Date.now() - this.reminderAt <= 1800000)
      this.record("reminder_follow_up", { action });
    this.reminderAt = 0;
  }
  preference(preference: string, on: boolean) {
    this.record("preference_changed", {
      preference,
      value: on ? "on" : "off",
      after_alert:
        Date.now() - Math.max(this.alertAt, this.reminderAt) <= 1800000,
    });
  }
}
