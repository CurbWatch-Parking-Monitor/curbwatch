import {
  Component,
  ChangeDetectionStrategy,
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
  Ticket,
  CityInfo,
  Enrolled,
  Inbox,
  History,
  message,
} from "./store";
import { Icon } from "./icons";
import { Developer } from "./developer";
import { states, services } from "./garage";
import { City, SYR, DC, NYC, places, money } from "./risk.ts";
@Component({
  selector: "cw-settings",
  imports: [FormsModule, DatePipe, Icon, Developer],
  templateUrl: "./settings.html",
  changeDetection: ChangeDetectionStrategy.Default,
})
export class Settings {
  @Input() page = "home";
  @Input({ required: true }) city!: City;
  @Input() nearby = false;
  @Input() install?: Event & { prompt: () => Promise<void> };
  @Output() close = new EventEmitter<void>();
  @Output() area = new EventEmitter<string>();
  @Output() reminders = new EventEmitter<void>();
  @ViewChild("dialog") dialog!: ElementRef<HTMLDialogElement>;
  store = inject(Store);
  pages: Record<string, string> = {
    home: "Settings",
    developer: "API access",
    account: "Account",
    profile: "Profile",
    monitor: "Ticket monitoring",
    inbox: "Notifications",
    history: "Parking history",
    privacy: "Data & privacy",
    plans: "Plan preview",
    tickets: "Ticket history",
  };
  accounts = ["account", "monitor", "inbox", "history", "profile", "plans"];
  names = places;
  locations = Object.entries(places);
  states = states;
  services = services;
  nyc = NYC;
  dc = DC;
  syr = SYR;
  money = money;
  plans = [
    ["Free", "Street activity by hour and day, reminders and ticket history"],
    ["Plus", "Everything in Free, favorite blocks and street comparisons"],
    ["Family", "Everything in Plus, household garage and family reminders"],
  ];
  types =
    "PAS COM OMT OMS SRF APP MOT ORG IRP TRC LMB OMR CMB MED SPO PSD OML".split(
      " ",
    );
  current = "login";
  email = "";
  first = "";
  last = "";
  password = "";
  confirmCode = "";
  newPassword = "";
  labels: Record<string, string> = {
    login: "Sign in",
    signup: "Create account",
    "password-reset": "Send reset code",
    "password-reset/confirm": "Reset password",
    "password-change": "Change password",
    logout: "Sign out",
  };
  busy = false;
  error = "";
  note = "";
  cities: CityInfo[] = [];
  vehicles: Enrolled[] = [];
  tickets: { number: string; details: Ticket }[] = [];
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
  ngOnChanges() {
    if (!Object.hasOwn(this.pages, this.page)) this.page = "home";
    this.show(this.page);
  }
  ngOnDestroy() {
    this.photo?.close();
  }
  get p() {
    return this.store.profile;
  }
  get permission() {
    return "PushManager" in window && "Notification" in window
      ? Notification.permission
      : "unavailable";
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
    if (page !== "profile") {
      this.photo?.close();
      this.photo = undefined;
    }
    this.page = page;
    this.error = "";
    this.note = "";
    this.mode("login");
    this.dialog?.nativeElement.scrollTo(0, 0);
    if (
      page === "monitor" ||
      page === "inbox" ||
      (page === "history" && this.store.user)
    ) {
      if (!this.store.user) {
        this.page = "account";
        return;
      }
      void this.run(async () => {
        if (page === "monitor") await this.load();
        else if (page === "history")
          this.history = await this.store.pages<History>("parking/");
        else this.messages = await this.store.pages<Inbox>("notifications/");
      });
    }
  }
  mode(mode: string) {
    this.current = mode;
    this.password = "";
    this.newPassword = "";
    this.confirmCode = "";
    this.error = "";
    this.note = "";
  }
  submit() {
    void this.run(async () => {
      const m = this.current;
      const body: Record<string, string> =
        m === "logout" ? {} : { email: this.email };
      if (m === "login" || m === "signup") body["password"] = this.password;
      if (m === "signup")
        Object.assign(body, { first_name: this.first, last_name: this.last });
      if (m === "password-change" || m === "password-reset/confirm") {
        body["new_password"] = this.newPassword;
        if (m === "password-change") body["current_password"] = this.password;
        else body["code"] = this.confirmCode;
      }
      await this.store.auth(m, body);
      if (
        this.store.user &&
        /^#settings\/developer(?:\/[\w-]{43})?$/.test(location.hash)
      )
        this.show("developer");
      if (this.store.user && location.hash === "#settings/inbox")
        setTimeout(() => this.show("inbox"));
      this.mode(m === "password-reset" ? "password-reset/confirm" : "login");
      if (m === "password-reset")
        this.note = "Check your email for the eight-digit code.";
      if (["password-change", "password-reset/confirm"].includes(m))
        this.note = "Password changed. Sign in again.";
      if (m === "logout") {
        this.email = "";
        this.vehicles = [];
        this.messages = [];
        this.tickets = [];
        this.history = [];
      }
    });
  }
  async load() {
    this.cities = (
      await this.store.public<{ results: CityInfo[] }>("cities/")
    ).results.filter((c) => c.ticket_checks && places[c.code]);
    if (!this.cities.some((c) => c.code === this.code))
      this.code = this.cities[0]?.code || SYR;
    this.vehicles = await this.store.pages<Enrolled>("vehicles/");
  }
  pickState(plate: string) {
    this.state = this.store.cars.find((c) => c.plate === plate)?.state || "NY";
  }
  enroll() {
    if (
      !confirm(
        "Authorize recurring checks? CurbWatch will keep this registration, ticket history and changes in your account until you stop monitoring.",
      )
    )
      return;
    void this.run(async () => {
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
          "? This deletes its account tickets and notifications. Your local vehicle stays saved.",
      )
    )
      void this.run(async () => {
        await this.store.private("vehicles/" + v.id + "/", "DELETE");
        await this.load();
      });
  }
  inspect(v: Enrolled) {
    this.selected = v;
    void this.run(async () => {
      this.tickets = await this.store.pages(
        "tickets/?vehicle=" + encodeURIComponent(v.id),
      );
      this.show("tickets");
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
  opt() {
    void this.run(() => this.store.consent(!this.store.saving));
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
    void this.store.saveProfile();
    this.show("home");
  }
  clear() {
    if (
      confirm(
        "Clear local stays, vehicles, profile and pending uploads from this browser? Account records will remain.",
      )
    )
      void this.run(async () => {
        if (this.p.remote) await this.store.schedule(false);
        await this.store.clearLocal();
        this.close.emit();
        location.reload();
      });
  }
}
