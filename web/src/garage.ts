import { ColoradoTickets } from "./colorado";
import { DatePipe } from "@angular/common";
import {
  Component,
  inject,
  Input,
  Output,
  EventEmitter,
  ChangeDetectionStrategy,
  ViewChild,
  ElementRef,
} from "@angular/core";
import { FormsModule } from "@angular/forms";
import { Icon } from "./icons";
import { TicketStatus } from "./ticket-status";
import {
  Store,
  Car,
  CityInfo,
  Enrolled,
  Ticket,
  garageFull,
  garageLimit,
  merge,
  balances,
  isAdjudicationPending,
  paid,
  message,
} from "./store";
import { BUFFALO, City, DC, MONTGOMERY, NYC, SYR, places, money, locateTicket, hr } from "./risk.ts";
import { normalizePlate } from "./candidates.js";

export const licenseTypes =
  "PAS COM OMT OMS SRF APP MOT ORG IRP TRC LMB OMR CMB MED SPO PSD OML".split(
    " ",
  );
export const states =
  "AL AK AZ AR CA CO CT DE DC FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY AS GU MP PR VI".split(
    " ",
  );
@Component({
  selector: "cw-vehicle-notifications",
  template: `
    @if (vehicle; as v) {
      <label class="row">
        Monitoring notifications
        <input
          #toggle
          type="checkbox"
          role="switch"
          [checked]="v.notifications_enabled"
          [disabled]="saving"
          (change)="save(v, toggle)"
        />
      </label>
    }
    @if (error) {
      <p class="error" role="alert">{{ error }}</p>
      @if (!vehicle) {
        <button class="soft" (click)="load()">Retry</button>
      }
    }
  `,
  changeDetection: ChangeDetectionStrategy.Default,
})
export class VehicleNotifications {
  @Input({ required: true }) registration!: Car | Enrolled;
  vehicle?: Enrolled;
  store = inject(Store);
  saving = false;
  error = "";

  ngOnInit() {
    void this.load();
  }
  async load() {
    this.error = "";
    const car = this.registration;
    if ("city" in car) {
      this.vehicle = car;
      return;
    }
    try {
      const state = car.state;
      const vehicles = await this.store.pages<Enrolled>("vehicles/");
      this.vehicle = vehicles.find(
        (v) => v.plate === car.plate && v.state === state,
      );
    } catch {
      this.error = "Couldn’t load monitoring notifications.";
    }
  }
  async save(v: Enrolled, toggle: HTMLInputElement) {
    this.saving = true;
    this.error = "";
    try {
      const result = await this.store.private<
        Pick<Enrolled, "notifications_enabled">
      >("vehicles/" + v.id + "/", "PATCH", {
        notifications_enabled: toggle.checked,
      });
      v.notifications_enabled = result.notifications_enabled;
    } catch {
      toggle.checked = v.notifications_enabled;
      this.error = "Couldn’t save monitoring notifications. Try again.";
    } finally {
      this.saving = false;
    }
  }
}

@Component({
  selector: "cw-garage",
  imports: [
    FormsModule,
    Icon,
    DatePipe,
    ColoradoTickets,
    VehicleNotifications,
    TicketStatus,
  ],
  templateUrl: "./garage.html",
  changeDetection: ChangeDetectionStrategy.Default,
})
export class Garage {
  @Input() city = SYR;
  @Input({ required: true }) offline!: City;
  @Output() expand = new EventEmitter<void>();
  @Output() configure = new EventEmitter<string>();
  @Output() place = new EventEmitter<string>();
  @Output() unfocus = new EventEmitter<void>();
  @ViewChild("video") video?: ElementRef<HTMLVideoElement>;
  store = inject(Store);
  page = "list";
  local = false;
  states = states;
  types = licenseTypes;
  license = "PAS";
  money = money;
  get inColorado() {
    return this.city.startsWith("us-co-");
  }
  montgomery = MONTGOMERY;
  cityChecks = false;
  names = places;
  buffalo = BUFFALO;
  dc = DC;
  nyc = NYC;
  syr = SYR;
  plate = "";
  name = "";
  state = "NY";
  notificationsEnabled = true;
  current = "";
  justEnrolled?: Enrolled;
  ticket?: Ticket;
  isAdjudicationPending = isAdjudicationPending;
  paid = paid;
  busy = false;
  error = "";
  destroyed = false;
  stream?: MediaStream;
  reader?: ReturnType<typeof import("./reader.js").createPlateReader>;
  scanning = false;
  private scanMethod: "camera" | "photo" = "camera";
  private scanned = "";
  scanMessage = "";
  candidates: string[] = [];
  version = 0;
  get car() {
    return this.store.cars.find((c) => c.plate === this.current);
  }
  get hasHistory() {
    return this.store.cars.length > 0 && this.store.cars.every((c) => c.success);
  }
  balanceText(car?: Car) {
    const { owed, pending } = balances(car ? [car] : this.store.cars);
    if (!pending) return `${money(owed)} owed`;
    if (!owed) return `${money(pending)} pending`;
    return `${money(owed)} owed · ${money(pending)} pending`;
  }
  get tickets() {
    return this.store.cars.reduce((a, c) => a + c.tickets.length, 0);
  }
  get localGarage() {
    return this.city === SYR || this.local;
  }
  get canPlace() {
    return (
      this.ticket?.location_name &&
      locateTicket(this.offline, this.ticket.location_name)
    );
  }
  ngOnInit() {
    if (this.localGarage) void this.refresh(true);
  }
  ngOnChanges() {
    this.stop();
    this.local = false;
    this.page = "list";
    if (this.city === MONTGOMERY) {
      this.cityChecks = false;
      const version = this.version;
      void this.store
        .private<{ results: CityInfo[] }>("cities/")
        .then(({ results }) => {
          if (this.version === version)
            this.cityChecks = results.some(
              (c) => c.code === this.city && c.ticket_checks,
            );
        })
        .catch(() => {
          /* Keep the map available during a capability outage. */
        });
    }
  }
  ngOnDestroy() {
    this.destroyed = true;
    this.stop();
  }
  home() {
    this.stop();
    this.page = "list";
    this.error = "";
    this.unfocus.emit();
  }
  detail(c: Car, enrolled?: Enrolled) {
    this.store.events.record("ticket_history_viewed", {entry:"garage"});
    this.page = "detail";
    this.justEnrolled = enrolled;
    this.current = c.plate;
    this.name = c.name;
    this.state = c.state;
    this.expand.emit();
    this.unfocus.emit();
    this.error = "";
  }
  addPage() {
    this.scanned = "";
    this.store.events.record("vehicle_add_started",{entry:"garage"});
    this.license = "PAS";
    this.plate = "";
    this.name = "";
    this.notificationsEnabled = true;
    this.state = this.city === MONTGOMERY && !this.local ? "MD" : "NY";
    this.error = "";
    this.page = "add";
    this.expand.emit();
  }
  async add() {
    const plate = normalizePlate(this.plate);
    if (this.busy || this.scanning) return;
    if (!/^[A-Z0-9]{1,10}$/.test(plate)) {
      this.error = "Enter a valid plate.";
      return;
    }
    if (this.store.cars.some((c) => c.plate === plate)) {
      this.error = "This plate is already in Vehicles.";
      return;
    }
    if (this.store.cars.length >= garageLimit) {
      this.error = garageFull;
      return;
    }
    const owner = this.store.user?.id;
    const state = this.state,
      license_type = this.license;
    this.busy = true;
    this.error = "";
    try {
      if (!owner) throw Error("Sign in to continue.");
      this.store.events.record("registration_entered", {
        method: this.scanned ? this.scanMethod : "typed",
        correction: !this.scanned
          ? "not_applicable"
          : this.scanned === plate
            ? "unchanged"
            : "edited",
      });
      const { saved, registrations } = await this.store.enroll({
        plate, state, license_type, name: this.name.trim(), tickets: [],
        added: Date.now(), checked: 0, success: 0,
      }, false, this.notificationsEnabled);
      if (owner !== this.store.user?.id || this.destroyed || this.page !== "add") return;
      if (this.localGarage) {
        const next = { ...saved };
        await this.readHistory(next, registrations);
        if (owner !== this.store.user?.id || this.destroyed) return;
        if (next.success || next.error) await this.store.garage(plate, next, saved);
        if (!this.destroyed && this.page === "add") this.detail(next, registrations[0]);
      } else {
        this.home();
        this.configure.emit("monitor");
      }
    } catch (e) {
      this.error = message(e);
    } finally {
      this.busy = false;
    }
  }
  // The garage displays Syracuse history. Other cities keep their own histories
  // in Ticket monitoring, even when the plate or ticket number matches.
  private async readHistory(c: Car, registrations: Enrolled[]) {
    const v = registrations.find((item) =>
      item.city === SYR && item.plate === c.plate && item.state === c.state
    );
    delete c.retryAt;
    c.checked = Date.now();
    c.error = "";
    if (!v) {
      c.error = "Syracuse monitoring is inactive. Saved history is still available.";
      return;
    }
    if (v.failures) c.error = "The latest Syracuse check failed. Showing saved history.";
    if (!v.last_success) return;
    const tickets: Ticket[] = [];
    try {
      for (let page = 1; ; page++) {
        const data = await this.store.ticketPage(v.id, page, tickets.map((t) => t.ticket_number));
        tickets.push(...data.results.map((t) => ({ ...t.details, ticket_number: t.number })));
        if (!data.next) break;
      }
      c.tickets = merge(c.tickets, tickets);
      c.success = Date.parse(v.last_success);
    } catch (e) {
      c.error = message(e);
    }
  }
  async refresh(auto = false, one?: Car) {
    if (this.busy || (auto && !navigator.onLine)) return;
    const cars = (one ? [one] : this.store.cars).filter(
      (c) => !auto || Date.now() - c.checked >= (c.success ? hr : 60_000),
    );
    if (!cars.length) return;
    const start = performance.now();
    const target = one ? "registration" : "garage";
    let failed = false;
    this.busy = true;
    this.error = "";
    const generation = this.store.generation;
    try {
      const registrations = await this.store.pages<Enrolled>("vehicles/");
      for (const c of cars) {
        if (this.destroyed || generation !== this.store.generation) return;
        const next = { ...c };
        await this.readHistory(next, registrations);
        failed ||= !!next.error;
        if (this.destroyed || generation !== this.store.generation) return;
        await this.store.garage(c.plate, next, c);
      }
    } catch (e) {
      failed = true;
      this.error = message(e);
    } finally {
      if (!auto && !this.destroyed && generation === this.store.generation) {
        const result = failed
          ? navigator.onLine
            ? "failed"
            : "offline"
          : "accepted";
        this.store.events.record("refresh_requested", { target, result });
        this.store.events.operation(
          "garage_sync",
          start,
          failed ? result : "success",
        );
      }
      this.busy = false;
    }
  }
  async edit(c: Car, remove = false) {
    if (
      remove &&
      !confirm(
        "Remove this vehicle and its garage history from your account? City monitoring continues until you stop it in Settings.",
      )
    )
      return;
    if (this.busy) return;
    this.busy = true;
    try {
      await this.store.garage(
        c.plate,
        remove
          ? undefined
          : {
              ...c,
              name: this.name.trim(),
            },
        c,
      );
      this.home();
    } catch (e) {
      this.error = message(e);
    } finally {
      this.busy = false;
    }
  }
  stop(result = "cancelled") {
    if (this.scanning && !this.destroyed)
      this.store.events.record("plate_scan_finished", {
        method: this.scanMethod,
        result,
      });
    this.version++;
    this.stream?.getTracks().forEach((t) => t.stop());
    this.stream = undefined;
    void this.reader?.close();
    this.reader = undefined;
    this.scanning = false;
  }
  selectPlate(text: string) {
    this.scanned = normalizePlate(text);
    this.plate = text;
    this.stop();
  }
  async scan(file?: File) {
    this.stop();
    this.scanMethod = file ? "photo" : "camera";
    this.scanned = "";
    const v = this.version;
    this.scanning = true;
    this.error = "";
    this.candidates = [];
    this.scanMessage = file
      ? "Reading photo…"
      : "Center the plate in the camera.";
    try {
      const { createPlateReader } = await import("./reader.js");
      if (v !== this.version) return;
      const reader = (this.reader = createPlateReader());
      const canvas = document.createElement("canvas"),
        g = canvas.getContext("2d")!;
      let prior: string[] = [];
      const read = async (src: CanvasImageSource, w: number, h: number) => {
        const hh = Math.min(h, w * 0.45);
        canvas.width = Math.min(1200, w);
        canvas.height = (canvas.width * hh) / w;
        g.drawImage(
          src,
          0,
          (h - hh) / 2,
          w,
          hh,
          0,
          0,
          canvas.width,
          canvas.height,
        );
        const candidates = (await reader.read(canvas)).map(
          (i) => i.plate,
        ) as string[];
        if (v !== this.version) return;
        this.candidates = file
          ? candidates
          : candidates.filter((t) => prior.includes(t));
        prior = candidates;
        if (this.candidates.length) {
          this.stop("recognized");
          return;
        }
        if (file) {
          this.error =
            "No clear plate found. Try a closer photo or enter it manually.";
          this.stop("no_match");
        }
      };
      if (file) {
        const image = await createImageBitmap(file);
        if (this.version === v) await read(image, image.width, image.height);
        image.close();
        return;
      }
      const prompt = await navigator.permissions
        ?.query({ name: "camera" as PermissionName })
        .then((s) => s.state === "prompt")
        .catch(() => false);
      if (v !== this.version) return;
      const stream = await navigator.mediaDevices
        .getUserMedia({
          video: { facingMode: { ideal: "environment" } },
          audio: false,
        })
        .catch((error) => {
          if (prompt && v === this.version)
            this.store.events.record("permission_result", {
              permission: "camera",
              result:
                error.name === "NotAllowedError" ? "denied" : "unavailable",
            });
          throw error;
        });
      if (this.version !== v) {
        stream.getTracks().forEach((t) => t.stop());
        return;
      }
      if (prompt)
        this.store.events.record("permission_result", {
          permission: "camera",
          result: "granted",
        });
      this.stream = stream;
      const video = this.video!.nativeElement;
      video.srcObject = stream;
      await video.play();
      while (v === this.version) {
        await read(video, video.videoWidth, video.videoHeight);
        await new Promise((r) => setTimeout(r, 180));
      }
    } catch {
      if (this.version === v) {
        this.stop("failed");
        this.error =
          "Scanner unavailable. Check your camera permission and connection or enter the plate.";
      }
    }
  }
}
