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
import { Store, Car, Ticket, merge, owed, paid, message } from "./store";
import { City, DC, NYC, SYR, money, locateTicket, hr } from "./risk.ts";
import { normalizePlate } from "./candidates.js";

export const licenseTypes =
  "PAS COM OMT OMS SRF APP MOT ORG IRP TRC LMB OMR CMB MED SPO PSD OML".split(
    " ",
  );
export const states =
  "AL AK AZ AR CA CO CT DE DC FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY AS GU MP PR VI".split(
    " ",
  );
export const services = [
  {
    label: "DC DMV ticket lookup",
    url: "https://prodpci.etimspayments.com/pbw/include/dc_parking/input.jsp?ticketType=P",
  },
  {
    label: "DC ticket alerts",
    url: "https://dmv.dc.gov/service/registration-ticket-alert-service-tas",
  },
  {
    label: "NYC Finance ticket lookup",
    url: "https://nycserv.nyc.gov/NYCServWeb/PVO_Search.jsp",
  },
];
@Component({
  selector: "cw-garage",
  imports: [FormsModule, Icon, DatePipe],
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
  pendingLookup?: { plate: string; tickets: Ticket[]; checked: number };
  services = services;
  money = money;
  dc = DC;
  nyc = NYC;
  syr = SYR;
  plate = "";
  name = "";
  state = "NY";
  confirmed = false;
  emptyPlate = "";
  checked = 0;
  current = "";
  ticket?: Ticket;
  owed = owed;
  paid = paid;
  busy = false;
  error = "";
  destroyed = false;
  stream?: MediaStream;
  reader?: ReturnType<typeof import("./reader.js").createPlateReader>;
  scanning = false;
  scanMessage = "";
  candidates: string[] = [];
  version = 0;
  get car() {
    return this.store.cars.find((c) => c.plate === this.current);
  }
  get total() {
    return this.store.cars.reduce((a, c) => a + owed(c), 0);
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
  detail(c: Car) {
    this.page = "detail";
    this.current = c.plate;
    this.name = c.name;
    this.state = c.state;
    this.expand.emit();
    this.unfocus.emit();
    this.error = "";
  }
  addPage() {
    this.license = "PAS";
    this.pendingLookup = undefined;
    this.plate = "";
    this.name = "";
    this.confirmed = false;
    this.state = "NY";
    this.emptyPlate = "";
    this.error = "";
    this.page = "add";
    this.expand.emit();
  }
  async lookup(plate: string) {
    if (!this.store.service) await this.store.restore();
    return (
      await this.store.request<{ tickets: Ticket[] }>("lookup/", "POST", {
        plate,
        confirmed: true,
      })
    ).tickets;
  }
  async add() {
    const plate = normalizePlate(this.plate);
    if (!/^[A-Z0-9]{1,10}$/.test(plate) || !this.confirmed || this.busy) {
      this.error = "Confirm the plate before checking.";
      return;
    }
    if (this.store.cars.some((c) => c.plate === plate)) {
      this.error = "This plate is already in Vehicles.";
      return;
    }
    const owner = this.store.user?.id;
    const state = this.state,
      license_type = this.license;
    this.busy = true;
    this.error = "";
    try {
      const verified =
        this.emptyPlate === plate && Date.now() - this.checked < 600000;
      // Keep the completed lookup for retries if enrollment fails.
      const cached = this.pendingLookup;
      const tickets =
        cached?.plate === plate && Date.now() - cached.checked < 600000
          ? cached.tickets
          : await this.lookup(plate);
      if (
        this.destroyed ||
        this.page !== "add" ||
        normalizePlate(this.plate) !== plate
      )
        return;
      if (owner !== this.store.user?.id) {
        this.confirmed = false;
        throw Error("Account changed. Confirm the plate again.");
      }
      if (tickets !== cached?.tickets)
        this.pendingLookup = { plate, tickets, checked: Date.now() };
      if (!verified && !tickets.length) {
        this.emptyPlate = plate;
        this.checked = Date.now();
        return;
      }
      const c = {
        plate,
        name: this.name.trim(),
        state,
        tickets: merge([], tickets),
        checked: Date.now(),
        success: Date.now(),
      };
      if (owner !== undefined) {
        await this.store.private("vehicles/garage/", "POST", {
          plate,
          state,
          license_type,
          confirmed: true,
        });
      }
      await this.store.garage(plate, c);
      this.pendingLookup = undefined;
      if (!this.destroyed && this.page === "add") this.detail(c);
    } catch (e) {
      this.error = message(e);
    } finally {
      this.busy = false;
    }
  }
  async refresh(auto = false, one?: Car) {
    if (this.busy) return;
    this.busy = true;
    this.error = "";
    try {
      for (const c of one ? [one] : this.store.cars) {
        if (this.destroyed) break;
        if (auto && (!navigator.onLine || Date.now() - c.checked < hr))
          continue;
        if (Date.now() - c.success < 60000) {
          if (!auto) this.error = "Please wait a minute between checks.";
          continue;
        }
        const next = { ...c, checked: Date.now(), error: "" };
        try {
          next.tickets = merge(c.tickets, await this.lookup(c.plate));
          next.success = Date.now();
        } catch (e) {
          next.error = message(e);
          this.error = next.error;
        }
        await this.store.garage(c.plate, next, c);
      }
    } catch (e) {
      this.error = message(e);
    } finally {
      this.busy = false;
    }
  }
  async edit(c: Car, remove = false) {
    if (
      remove &&
      !confirm(
        "Remove this vehicle and its local tickets? Account monitoring will continue.",
      )
    )
      return;
    try {
      await this.store.garage(
        c.plate,
        remove
          ? undefined
          : { ...c, name: this.name.trim(), state: this.state },
        c,
      );
      this.home();
    } catch (e) {
      this.error = message(e);
    }
  }
  stop() {
    this.version++;
    this.stream?.getTracks().forEach((t) => t.stop());
    this.stream = undefined;
    void this.reader?.close();
    this.reader = undefined;
    this.scanning = false;
  }
  selectPlate(text: string) {
    this.plate = text;
    this.confirmed = false;
    this.stop();
  }
  async scan(file?: File) {
    this.stop();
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
          this.stop();
          return;
        }
        if (file) {
          this.error =
            "No clear plate found. Try a closer photo or enter it manually.";
          this.stop();
        }
      };
      if (file) {
        const image = await createImageBitmap(file);
        if (this.version === v) await read(image, image.width, image.height);
        image.close();
        return;
      }
      const stream = await navigator.mediaDevices.getUserMedia({
        video: { facingMode: { ideal: "environment" } },
        audio: false,
      });
      if (this.version !== v) {
        stream.getTracks().forEach((t) => t.stop());
        return;
      }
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
        this.stop();
        this.error =
          "Scanner unavailable. Check your camera permission and connection or enter the plate.";
      }
    }
  }
}
