import {
  Component,
  ChangeDetectionStrategy,
  SimpleChanges,
  Input,
  Output,
  EventEmitter,
  inject,
  ViewChild,
  ElementRef,
} from "@angular/core";
import { normalizePlate } from "./candidates.js";
import { DatePipe } from "@angular/common";
import { Legal } from "./legal";
import { FormsModule } from "@angular/forms";
import {
  Store,
  AccountTicket,
  CityInfo,
  Enrolled,
  History,
  message,
} from "./store";
import { Icon } from "./icons";
import { TicketStatus } from "./ticket-status";
import { Developer } from "./developer";
import { BugReport } from "./bug-report";
import { settingsPages } from "./routes";
import { states, licenseTypes, VehicleNotifications } from "./garage";
import { City, MONTGOMERY, NYC, places, money } from "./risk.ts";
@Component({
  selector: "cw-settings",
  imports: [
    FormsModule,
    Legal,
    DatePipe,
    Icon,
    Developer,
    BugReport,
    VehicleNotifications,
    TicketStatus,
  ],
  templateUrl: "./settings.html",
  changeDetection: ChangeDetectionStrategy.Default,
})
export class Settings {
  @Input({ required: true }) maps!: import("./offline-maps").OfflineMaps;
  @Input() page = "home";
  @Input({ required: true }) city!: City;
  @Input() nearby = false;
  @Input() install?: Event & { prompt: () => Promise<void> };
  @Output() close = new EventEmitter<void>();
  @Output() area = new EventEmitter<string>();
  @Output() reminders = new EventEmitter<void>();
  @ViewChild("dialog") dialog!: ElementRef<HTMLDialogElement>;
  store = inject(Store);
  pages = settingsPages;
  accounts = ["monitor", "history", "profile", "report", "developer", "plans"];
  names: Record<string, { name: string }> = {
    ...places,
    [MONTGOMERY]: { name: "Montgomery County, MD" },
  };
  agencies: CityInfo[] = [];
  states = states;
  nyc = NYC;
  money = money;
  plans = [
    ["Free", "Street activity by hour and day, reminders and ticket history"],
    ["Plus", "Everything in Free, favorite blocks and street comparisons"],
    ["Family", "Everything in Plus, household garage and family reminders"],
  ];
  types = licenseTypes;
  changingPassword = false;
  password = "";
  newPassword = "";
  busy = false;
  error = "";
  cities: CityInfo[] = [];
  vehicles: Enrolled[] = [];
  tickets: AccountTicket[] = [];
  ticketCount = 0;
  nextTicketPage?: number;
  selected?: Enrolled;
  fortCollinsMessage = "";
  registrations: Enrolled[] = [];
  registration?: Enrolled;
  locations: Enrolled[] = [];
  history: History[] = [];
  plate = "";
  state = "NY";
  license = "";
  profile = { ...this.store.profile };
  photo?: ImageBitmap;
  zoom = 1;
  dx = 0;
  dy = 0;
  @ViewChild("crop") crop?: ElementRef<HTMLCanvasElement>;
  ngAfterViewInit() {
    this.dialog.nativeElement.showModal();
  }
  ngOnChanges(changes: SimpleChanges) {
    // A background map refresh replaces the city object. Keep the open
    // panel and its in-flight ticket requests intact until navigation.
    if (!changes["page"]) return;
    if (!Object.hasOwn(this.pages, this.page)) this.page = "home";
    this.show(this.page);
  }
  ngOnDestroy() {
    this.photo?.close();
  }
  get p() {
    return this.store.profile;
  }
  async run(fn: () => Promise<void>) {
    if (this.busy) return;
    this.error = "";
    this.busy = true;
    try {
      await fn();
    } catch (e) {
      this.error = message(e);
    } finally {
      this.busy = false;
    }
  }
  show(page: string) {
    if (page === "plans")
      this.store.events.record("plan_previewed", { action: "view" });
    if (page !== "profile") {
      this.photo?.close();
      this.photo = undefined;
    }
    this.page = page;
    this.fortCollinsMessage = "";
    this.error = "";
    this.changingPassword = false;
    this.password = this.newPassword = "";
    this.dialog?.nativeElement.scrollTo(0, 0);
    if (page === "monitor" || page === "tickets") {
      void this.run(async () => {
        await this.load();
        if (this.page === "tickets" && this.selected) await this.loadTickets();
      });
    } else if (page === "history") {
      void this.run(async () => {
        this.history = await this.store.pages<History>("parking/");
      });
    }
  }
  signOut() {
    void this.run(() => this.store.auth("logout", {}));
  }
  changePassword() {
    void this.run(() =>
      this.store.auth("password-change", {
        current_password: this.password,
        new_password: this.newPassword,
      }),
    );
  }
  async load(preferred = this.selected) {
    const [cities, vehicles] = await Promise.all([
      this.store.pages<CityInfo>("cities/"),
      this.store.pages<Enrolled>("vehicles/"),
    ]);
    for (const city of cities) {
      if (!places[city.code]) this.names[city.code] = city;
    }
    this.cities = cities.filter(
      (c) => c.ticket_checks && !c.summary?.ticket_only,
    );
    this.agencies = cities.filter(
      (c) => c.ticket_checks && c.summary?.ticket_only && c.summary.provider,
    );
    this.vehicles = vehicles;
    this.registrations = vehicles.filter(
      (v, i) =>
        vehicles.findIndex(
          (car) => car.state === v.state && car.plate === v.plate,
        ) === i,
    );
    const current =
      vehicles.find((v) => v.id === preferred?.id) ??
      vehicles.find((v) => v.city === this.city.code) ??
      vehicles[0];
    this.selectVehicle(current, false);
  }
  selectVehicle(car?: Enrolled, fetch = true) {
    this.fortCollinsMessage = "";
    this.locations = car
      ? this.vehicles.filter(
          (v) => v.plate === car.plate && v.state === car.state,
        )
      : [];
    this.registration = this.locations[0];
    this.selected =
      this.locations.find((v) => v.city === this.city.code) ?? car;
    if (fetch && this.page === "tickets" && this.selected)
      this.inspect(this.selected);
  }
  get pendingPermissions() {
    if (
      !this.selected ||
      ["AS", "GU", "MP", "PR", "VI"].includes(this.selected.state)
    )
      return [];
    return this.agencies.filter(
      (agency) => !this.locations.some((v) => v.city === agency.code),
    );
  }
  checkFortCollins(v: Enrolled) {
    if (
      this.busy ||
      !confirm(
        `Send ${v.state} ${v.plate} to Fort Collins Parking Services (T2) for one search? CurbWatch won’t save the response or start recurring checks. If the result is unclear, authorized staff can find this registration for up to 24 hours.`,
      )
    )
      return;
    this.fortCollinsMessage = "";
    void this.run(async () => {
      const reply = await this.store.private<{ result: string }>(
        `vehicles/${v.id}/fort-collins/`,
        "POST",
        { plate: v.plate, state: v.state, confirmed: true },
      );
      if (this.page !== "monitor" || this.selected !== v) return;
      this.fortCollinsMessage =
        reply.result === "no_vehicle_match"
          ? "Fort Collins found no matching vehicle. Check the plate and state. Recent tickets may take until the next business day to appear."
          : "CurbWatch couldn’t verify the result. Contact Fort Collins Parking Services to check for tickets.";
    });
  }
  authorizeAgency(v: Enrolled, agency: CityInfo) {
    if (
      !confirm(
        `Authorize recurring checks for ${v.state} ${v.plate} with ${agency.name}? ${agency.summary?.provider} receives your plate and state. CurbWatch saves matching tickets to your account.`,
      )
    )
      return;
    void this.run(async () => {
      await this.store.private("vehicles/", "POST", {
        city: agency.code,
        plate: v.plate,
        state: v.state,
        confirmed: true,
      });
      await this.load();
    });
  }
  enroll() {
    const plate = normalizePlate(this.plate);
    if (!/^[A-Z0-9]{1,10}$/.test(plate)) {
      this.error = "Enter a valid plate.";
      return;
    }
    if (
      !confirm(
        `Authorize recurring checks for ${this.state} ${plate} in all supported locations, including future ones? Agencies requiring separate permission are excluded. CurbWatch shares registration details with ticket services, including your license type with NYC Open Data, and saves matching tickets to your account.`,
      )
    )
      return;
    void this.run(async () => {
      this.store.events.record("registration_entered", {
        method: "typed",
        correction: "not_applicable",
      });
      const saved = await this.store.private<Enrolled[]>(
        "vehicles/garage/",
        "POST",
        {
          plate,
          state: this.state,
          license_type: this.license,
          confirmed: true,
        },
      );
      if (
        !saved.length ||
        saved.some((v) => v.plate !== plate || v.state !== this.state)
      )
        throw Error("Couldn’t confirm the saved registration.");
      this.plate = "";
      this.license = "";
      await this.store.loadAccount();
      await this.load(saved[0]);
      this.dialog.nativeElement.scrollTo(0, 0);
    });
  }
  remove(v: Enrolled) {
    if (
      !confirm(
        `Stop monitoring ${v.state} ${v.plate} everywhere? This deletes its account tickets and notifications in all locations. Your garage entry stays saved.`,
      )
    )
      return;
    void this.run(async () => {
      await this.store.private("vehicles/garage/" + v.id + "/", "DELETE");
      await this.load();
    });
  }
  inspect(v: Enrolled) {
    this.selected = v;
    void this.run(() => this.loadTickets());
  }
  async loadTickets() {
    this.store.events.record("ticket_history_viewed", { entry: "monitoring" });
    this.nextTicketPage = 1;
    this.tickets = [];
    this.ticketCount = 0;
    await this.fetchTickets();
  }
  moreTickets() {
    void this.run(() => this.fetchTickets());
  }
  private async fetchTickets() {
    const v = this.selected,
      page = this.nextTicketPage;
    if (!v || !page) return;
    const data = await this.store.ticketPage(
      v.id,
      page,
      this.tickets.map((t) => t.number),
    );
    if (this.selected !== v || this.page !== "tickets") return;
    this.ticketCount = data.count;
    this.tickets.push(...data.results);
    this.nextTicketPage = data.next ? page + 1 : undefined;
  }
  togglePush() {
    void this.run(() => this.store.togglePush());
  }
  background() {
    void this.run(() => this.store.schedule(!this.p.remote));
  }
  importData() {
    if (
      confirm(
        "Save the selected vehicle registrations and ticket history, parking locations and profile to this account? This replaces matching profile fields. Only continue if you authorize recurring checks in current and future supported locations. Agencies that require separate permission are excluded.",
      )
    )
      void this.run(() => this.store.importLegacy());
  }
  async image(file?: File) {
    if (!file) return;
    try {
      this.photo?.close();
      this.photo = await createImageBitmap(file);
      this.zoom = 1;
      this.dx = this.dy = 0;
      setTimeout(() => this.draw());
    } catch {
      this.error = "Please choose another photo.";
    }
  }
  draw() {
    const img = this.photo,
      c = this.crop?.nativeElement;
    if (!img || !c) return;
    const side = Math.min(img.width, img.height) / this.zoom;
    c.getContext("2d")!.drawImage(
      img,
      ((img.width - side) * (this.dx + 1)) / 2,
      ((img.height - side) * (this.dy + 1)) / 2,
      side,
      side,
      0,
      0,
      512,
      512,
    );
  }
  save() {
    if (this.photo)
      this.profile.avatar = this.crop!.nativeElement.toDataURL(
        "image/jpeg",
        0.86,
      );
    Object.assign(this.p, {
      name: this.profile.name.trim(),
      email: this.profile.email.trim(),
      avatar: this.profile.avatar,
    });
    void this.run(async () => {
      if (await this.store.saveProfile()) this.show("home");
    });
  }
}
