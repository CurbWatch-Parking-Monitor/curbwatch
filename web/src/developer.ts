import { Component, ChangeDetectionStrategy, inject } from "@angular/core";
import { DatePipe } from "@angular/common";
import { FormsModule } from "@angular/forms";
import { Store, message } from "./store";
import { appRoute } from "./routes";

type Vehicle = { id: string; city_id: string; plate: string; state: string };
type Grant = { id: string; scopes: string[]; vehicles: string[] };
type Bucket = { remaining: number; pending: number; limit: number };
type Access = {
  key?: Grant & { prefix: string; created: string; last_used?: string };
  vehicles: Vehicle[];
  usage: {
    plan: string;
    reads: Bucket;
    checks: Bucket;
    reset_at: string;
    requests_per_second: number;
    webhook_destinations: number;
  };
  scopes: string[];
  events: string[];
  docs: string;
  mcp: string;
  hooks: {
    id: string;
    vehicles: string[];
    destination: string;
    verified: boolean;
    paused: boolean;
    events: string[];
    history: {
      created: string;
      event: string;
      state: string;
      attempts: number;
      status?: number;
    }[];
  }[];
  agents: (Grant & { label: string })[];
  consent?: { host: string; label: string; scopes: string[] };
  secret?: string;
  signing_secret?: string;
  redirect?: string;
};

@Component({
  selector: "cw-developer",
  imports: [FormsModule, DatePipe],
  templateUrl: "./developer.html",
  changeDetection: ChangeDetectionStrategy.Default,
  styles: [
    `
      :host {
        display: grid;
        gap: 16px;
        overflow-wrap: anywhere;
      }
      .limits {
        display: grid;
        gap: 11px;
        border-radius: 18px;
        background: var(--soft);
        padding: 16px;
      }
      .limits b {
        font-variant-numeric: tabular-nums;
      }
      .line {
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 8px;
        flex-wrap: wrap;
      }
      .numbers {
        display: flex;
        gap: 24px;
      }
      .numbers b {
        display: block;
        font-size: 1.35rem;
        letter-spacing: -0.04em;
      }
      summary {
        cursor: pointer;
        color: var(--link);
        font-size: 1rem;
        padding: 10px 0;
      }
      fieldset {
        padding: 0;
        border: 0;
        min-width: 0;
        margin: 0;
      }
      code {
        display: block;
        background: var(--wash);
        font-size: 0.85rem;
        padding: 11px;
        border-radius: 10px;
        user-select: all;
      }
      .notice {
        border: 1px solid var(--blue);
        border-radius: 16px;
        padding: 14px;
      }
      .line button {
        min-height: 36px;
        font-weight: 600;
      }
    `,
  ],
})
export class Developer {
  store = inject(Store);
  path = "profile/api-key/";
  nonce = appRoute(location.hash)?.nonce || "";
  data?: Access;
  busy = false;
  error = "";
  note = "";
  password = "";
  destination = "";
  editing = false;
  selected: string[] = ["activity:read"];
  cars: string[] = [];
  events: string[] = [];
  hookCars: string[] = [];
  grant: string[] = [];
  grantCars: string[] = [];
  labels: Record<string, string> = {
    "activity:read": "Parking activity",
    "vehicles:read": "List vehicles",
    "tickets:read": "Read tickets and balances",
    "checks:run": "Run fresh checks",
  };
  ngOnInit() {
    void this.refresh();
  }
  toggle(items: string[], id: string) {
    const n = items.indexOf(id);
    if (n < 0) items.push(id);
    else items.splice(n, 1);
  }
  get keyCars() {
    return (
      this.data?.vehicles.filter((v) =>
        this.data?.key?.vehicles.includes(v.id),
      ) || []
    );
  }
  get allowedEvents() {
    return (
      this.data?.events.filter((e) =>
        this.data?.key?.scopes.includes(
          e.startsWith("ticket.") ? "tickets:read" : "checks:run",
        ),
      ) || []
    );
  }
  vehicleNames(ids: string[]) {
    return this.keyCars
      .filter((car) => ids.includes(car.id))
      .map((car) => `${car.state} ${car.plate} · ${car.city_id}`)
      .join(", ");
  }
  async refresh() {
    await this.run(async () => {
      this.data = await this.store.private<Access>(this.path);
      this.editing = !this.data.key;
      if (this.nonce) await this.consent();
    });
  }
  async consent() {
    const { consent } = await this.store.private<Access>(
      this.path + "?consent=" + this.nonce,
    );
    if (this.data) this.data.consent = consent;
    this.grant = (consent?.scopes || []).filter(
      (s) => s !== "checks:run" && this.data?.key?.scopes.includes(s),
    );
    this.grantCars = [];
  }
  async run(fn: () => Promise<void>) {
    if (this.busy) return;
    this.busy = true;
    this.error = "";
    this.note = "";
    try {
      await fn();
    } catch (e) {
      this.error = message(e);
    } finally {
      this.busy = false;
      this.password = "";
    }
  }
  replace() {
    this.selected = [...(this.data?.key?.scopes || [])];
    this.cars = [...(this.data?.key?.vehicles || [])];
    this.editing = true;
  }
  save() {
    if (
      this.data?.key &&
      !confirm(
        "Replace your key? Connected agents will lose access and webhooks will stop.",
      )
    )
      return;
    this.change(this.data?.key ? "replace" : "create", {
      password: this.password,
      scopes: this.selected,
      vehicles: this.cars,
    });
  }
  change(action: string, values: object = {}) {
    if (
      ["revoke", "disconnect", "remove", "rotate"].includes(action) &&
      !confirm(
        {
          revoke: "Revoke this key and disconnect its integrations?",
          disconnect: "Disconnect this agent?",
          remove: "Remove this destination and its history?",
          rotate: "Replace the webhook signing secret?",
        }[action] || "",
      )
    )
      return;
    void this.run(async () => {
      const result = await this.store.private<Access>(this.path, "POST", {
        key: this.data?.key?.id,
        action,
        ...values,
      });
      if (result.redirect) {
        location.replace(result.redirect);
        return;
      }
      this.data = result;
      this.editing = !result.key;
      this.destination = "";
      this.events = [];
      this.hookCars = [];
      if (action === "revoke") {
        this.selected = ["activity:read"];
        this.cars = [];
      }
      if (this.nonce) await this.consent();
    });
  }
  async copy(text: string) {
    try {
      await navigator.clipboard.writeText(text);
      this.note = "Copied.";
    } catch {
      this.note = "Select the text and copy it manually.";
    }
  }
}
