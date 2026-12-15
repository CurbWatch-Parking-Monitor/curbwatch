import {
  ChangeDetectionStrategy,
  Component,
  EventEmitter,
  Output,
  inject,
} from "@angular/core";
import { FormsModule } from "@angular/forms";
import { bugReporter } from "./monitoring";
import { Store } from "./store";

@Component({
  selector: "cw-bug-report",
  imports: [FormsModule],
  changeDetection: ChangeDetectionStrategy.Default,
  template: `
    @if (reporter === undefined) {
      <p role="status">Opening bug report…</p>
    } @else if (!reporter) {
      <p>
        Bug reporting is unavailable. Email
        <a href="mailto:hello@curbwatch.io">hello&#64;curbwatch.io</a>
        to report the issue.
      </p>
    } @else if (sent) {
      <div class="list">
        <p role="status">
          Report sent. Thanks for helping us improve CurbWatch.
        </p>
        <button class="primary" (click)="done.emit()">Done</button>
      </div>
    } @else {
      <form class="list" (ngSubmit)="submit()">
        <label>
          What happened?
          <textarea
            name="description"
            rows="6"
            required
            placeholder="Describe what you did and what you expected."
            aria-describedby="report-hint"
            [(ngModel)]="description"
            [readOnly]="sending"
          ></textarea>
        </label>
        <p class="fine" id="report-hint">
          Leave out plates, ticket numbers and personal details.
        </p>
        @if (length > limit) {
          <p class="error" role="alert">
            Your report is too long ({{ length }}/{{ limit }} characters).
          </p>
        }
        <p>
          Sentry receives your account ID, name and sign-in email with this
          report so we can send you updates.
        </p>
        @if (!online) {
          <p role="status">Reconnect to send your report.</p>
        } @else if (failed) {
          <p role="alert" class="error">
            Couldn’t send your report. Try again or email
            <a href="mailto:hello@curbwatch.io">hello&#64;curbwatch.io</a>.
          </p>
        }
        <button class="primary" [disabled]="!canSend">
          {{ sending ? "Sending…" : "Send report" }}
        </button>
      </form>
    }
  `,
})
export class BugReport {
  @Output() done = new EventEmitter<void>();
  private store = inject(Store);
  reporter?: Awaited<typeof bugReporter>;
  description = "";
  sending = false;
  failed = false;
  sent = false;
  readonly limit = 4096;

  async ngOnInit() {
    this.reporter = await bugReporter;
  }

  get online() {
    return navigator.onLine;
  }

  get length() {
    // Sentry measures the limit in Unicode code points.
    return Array.from(this.description).length;
  }

  get canSend() {
    return (
      this.online &&
      !this.sending &&
      !this.sent &&
      this.length <= this.limit &&
      !!this.description.trim()
    );
  }

  async submit() {
    const account = this.store.user;
    if (!this.canSend || !this.reporter || !account) return;
    this.sending = true;
    this.failed = false;
    try {
      await this.reporter(this.description.trim(), account);
      this.description = "";
      this.sent = true;
    } catch {
      this.failed = true;
    } finally {
      this.sending = false;
    }
  }
}
