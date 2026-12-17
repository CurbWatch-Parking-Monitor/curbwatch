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
import { DatePipe } from "@angular/common";
import { FormsModule } from "@angular/forms";
import {
  Store,
  AccountTicket,
  CityInfo,
  Enrolled,
  Inbox,
  History,
  message,
} from "./store";
import { Icon } from "./icons";
import { TicketStatus } from "./ticket-status";
import { Developer } from "./developer";
import { BugReport } from "./bug-report";
import { settingsPages } from "./routes";
import { states, licenseTypes, VehicleNotifications } from "./garage";
import { City, SYR, BUFFALO, DC, MONTGOMERY, NYC, places, money } from "./risk.ts";
@Component({
  selector: "cw-settings",
  imports: [
    FormsModule,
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
  accounts = [
    "monitor",
    "inbox",
    "history",
    "profile",
    "report",
    "developer",
    "plans",
  ];
  names: Record<string, { name: string }> = {
    ...places,
    [MONTGOMERY]: { name: "Montgomery County, MD" },
  };
  agencies: Record<string, CityInfo> = {};
  get maryland() {
    return this.code.startsWith("us-md-");
  }
  locations = Object.entries(places);
  countyStates = states.filter((s) => !["AS", "GU", "MP", "PR", "VI"].includes(s));
  states = states;
  nyc = NYC;
  buffalo = BUFFALO;
  dc = DC;
  montgomery = MONTGOMERY;
  syr = SYR;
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
  messages: Inbox[] = [];
  history: History[] = [];
  code = SYR;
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
    if (page === "plans") this.store.events.record("plan_previewed",{action:"view"});
    if (page !== "profile") {
      this.photo?.close();
      this.photo = undefined;
    }
    this.page = page;
    this.error = "";
    this.changingPassword = false;
    this.password = this.newPassword = "";
    this.dialog?.nativeElement.scrollTo(0, 0);
    if (page === "monitor" || page === "inbox" || page === "history") {
      void this.run(async () => {
        if (page === "monitor") await this.load();
        else if (page === "history")
          this.history = await this.store.pages<History>("parking/");
        else this.messages = await this.store.pages<Inbox>("notifications/");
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
  async load() {
    const results = await this.store.pages<CityInfo>("cities/");
    this.agencies = {};
    for (const city of results) {
      if (city.code.startsWith("us-md-") && city.summary?.ticket_only) {
        this.agencies[city.code] = city;
      }
      if (!places[city.code]) this.names[city.code] = { name: city.name };
    }
    this.cities = results.filter((c) => c.ticket_checks);
    if (this.city.code === MONTGOMERY && this.cities.some((c) => c.code === MONTGOMERY)) {
      this.code = MONTGOMERY;
      this.state = "MD";
    } else if (!this.cities.some((c) => c.code === this.code)) {
      this.code = this.cities[0]?.code || SYR;
      if (this.maryland) this.state = "MD";
    }
    this.vehicles = await this.store.pages<Enrolled>("vehicles/");
  }
  pickState(plate: string) {
    this.state = this.store.cars.find((c) => c.plate === plate)?.state || "NY";
  }
  enroll() {
    if (
      !confirm(
        this.agencies[this.code]
          ? "Authorize recurring checks for this agency? CurbWatch keeps its ticket history until you stop monitoring."
          : "Authorize recurring checks here and in new locations as we add them? Agencies that require separate permission are excluded.",
      )
    )
      return;
    void this.run(async () => {
      if (this.code !== SYR) this.store.events.record("registration_entered",{method:"typed",correction:"not_applicable"});
      await this.store.private("vehicles/", "POST", {
        plate: this.plate,
        state: this.state,
        city: this.code,
        confirmed: true,
        ...(this.code === NYC ? { license_type: this.license } : {}),
      });
      this.plate = "";
      this.license = "";
      await this.load();
    });
  }
  remove(v: Enrolled) {
    if (
      confirm(
        "Stop monitoring " +
          v.plate +
          " in " +
          (this.names[v.city]?.name || v.city) +
          "? This deletes its tickets and notifications for this location. Your garage entry stays saved.",
      )
    )
      void this.run(async () => {
        await this.store.private("vehicles/" + v.id + "/", "DELETE");
        await this.load();
      });
  }
  inspect(v: Enrolled) {
    if (this.busy) return;
    this.selected = v;
    this.nextTicketPage = 1;
    this.tickets = [];
    this.ticketCount = 0;
    this.store.events.record("ticket_history_viewed",{entry:"monitoring"});
    this.show("tickets");
    this.moreTickets();
  }
  moreTickets() {
    const v = this.selected, page = this.nextTicketPage;
    if (!v || !page) return;
    void this.run(async () => {
      const data = await this.store.ticketPage(v.id, page, this.tickets.map((t) => t.number));
      if (this.selected !== v || this.page !== "tickets") return;
      this.ticketCount = data.count;
      this.tickets.push(...data.results);
      this.nextTicketPage = data.next ? page + 1 : undefined;
    });
  }
  read(m: Inbox) {
    void this.run(async () => {
      await this.store.private("notifications/" + m.id + "/read/", "POST", {});
      m.read_at = new Date().toISOString();
    });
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
