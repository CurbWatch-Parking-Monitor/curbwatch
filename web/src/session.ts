import {
  Component,
  ChangeDetectionStrategy,
  HostListener,
  inject,
  ViewChild,
} from "@angular/core";
import { Legal } from "./legal";
import { FormsModule } from "@angular/forms";
import { App } from "./app";
import { appRoute } from "./routes";
import { Store, message } from "./store";

const actions = {
  login: "Log in",
  signup: "Sign up",
  "password-reset": "Send reset code",
  "password-reset/confirm": "Reset password",
};
type Mode = keyof typeof actions;

@Component({
  selector: "cw-auth",
  imports: [FormsModule, Legal],
  templateUrl: "./auth.html",
  styleUrl: "./auth.css",
  changeDetection: ChangeDetectionStrategy.Default,
})
class Auth {
  store = inject(Store);
  actions = actions;
  mode: Mode = location.hash === "#signup" ? "signup" : "login";
  first = "";
  last = "";
  email = "";
  password = "";
  code = "";
  error = "";
  note = this.store.note;
  busy = false;

  @HostListener("window:hashchange")
  route() {
    this.show(location.hash === "#signup" ? "signup" : "login");
  }

  show(mode: Mode) {
    this.mode = mode;
    this.password = this.code = this.error = this.note = "";
    // Keep notification, settings and map links intact throughout recovery too.
    if (
      (mode === "login" || mode === "signup") &&
      ["", "#login", "#signup"].includes(location.hash)
    )
      history.replaceState(null, "", "#" + mode);
  }

  async retry() {
    this.busy = true;
    await this.store.restore();
    this.busy = false;
  }

  async submit() {
    if (this.busy) return;
    this.busy = true;
    this.error = this.note = "";
    const mode = this.mode;
    const body: Record<string, string> = { email: this.email.trim() };
    if (mode === "login" || mode === "signup") body["password"] = this.password;
    if (mode === "signup")
      Object.assign(body, {
        first_name: this.first.trim(),
        last_name: this.last.trim(),
      });
    if (mode === "password-reset/confirm")
      Object.assign(body, { code: this.code, new_password: this.password });

    try {
      await this.store.auth(mode, body);
      if (mode === "password-reset") {
        this.show("password-reset/confirm");
        this.note = "Check your email for the eight-digit code.";
      } else if (mode === "password-reset/confirm") {
        this.show("login");
        this.note = "Password changed. Log in with your new password.";
      }
    } catch (error) {
      this.error = message(error);
    } finally {
      this.busy = false;
    }
  }
}

@Component({
  selector: "cw-app",
  imports: [App, Auth],
  changeDetection: ChangeDetectionStrategy.Default,
  template: `
    @if (checking) {
      <main [class.dark]="dark">
        <div class="loading" role="status">Opening CurbWatch…</div>
      </main>
    } @else if (store.user) {
      <cw-parking />
    } @else {
      <main [class.dark]="dark"><cw-auth /></main>
    }
  `,
})
export class Session {
  @ViewChild(App) app?: App;
  store = inject(Store);
  checking = true;
  media = matchMedia("(prefers-color-scheme: dark)");
  dark = this.media.matches;

  @HostListener("window:hashchange")
  checkRoute() {
    if (
      ["/", "/index.html"].includes(location.pathname) &&
      appRoute(location.hash)
    )
      return true;
    location.replace("/404.html");
    return false;
  }

  async ngOnInit() {
    if (!this.checkRoute()) return;
    this.media.addEventListener(
      "change",
      (event) => (this.dark = event.matches),
    );
    const initialAccount = this.store.restore();
    navigator.serviceWorker?.addEventListener("message", async ({ data }) => {
      if (data?.page !== "vehicles" && data?.page !== "parked") return;
      const ticketAlert = data.page === "vehicles";
      // On a cold launch wait for the existing cookie check, never a future login.
      if (this.checking) await initialAccount;
      if (this.store.user) {
        if (ticketAlert) this.store.events.alert("web_push");
        else if (
          !data.local ||
          this.store.current?.owner === this.store.user.id
        ) {
          this.store.events.reminder(
            data.kind,
            "opened",
            data.local ? "local" : "web_push",
          );
        }
      }
      if (!this.app?.city) {
        // A notification can arrive while the driver is still logging in.
        history.replaceState(null, "", ticketAlert ? "#settings/tickets" : "#parked");
      } else if (ticketAlert) this.app.configure("tickets");
      else this.app.go("parked");
    });
    await initialAccount;
    this.checking = false;
  }

  @HostListener("window:pageshow", ["$event"])
  async resume(event: PageTransitionEvent) {
    if (!event.persisted) return;
    this.checking = true;
    this.store.setUser();
    await this.store.restore();
    this.checking = false;
  }

  @HostListener("window:online")
  reconnect() {
    if (!this.store.user) void this.store.restore();
  }
}
