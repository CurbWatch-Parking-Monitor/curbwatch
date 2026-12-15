import { Component, Input } from "@angular/core";
import { SYR } from "./risk.ts";
import { isAdjudicationPending, isPaid, Ticket } from "./store";

@Component({
  selector: "cw-ticket-status",
  host: {
    "[attr.data-standing]": "standing",
    "[attr.title]": "full ? null : label",
  },
  template: `{{ (!full && standing) || label }}`,
})
export class TicketStatus {
  @Input({ required: true }) ticket!: Ticket;
  @Input() city?: string = SYR;
  @Input() full = false;

  get pending() {
    return this.city === SYR && isAdjudicationPending(this.ticket);
  }

  get label() {
    // Older garage records still carry the generic "Status 13" label.
    return this.pending
      ? "Adjudication pending"
      : this.ticket.status || "Unknown";
  }

  get standing() {
    const t = this.ticket;
    if (this.pending) return "Pending";
    if ((t.balance_cents ?? 0) > 0) return "Owed";
    if (isPaid(t)) return "Paid";
    if (t.status_id === 12 || t.status === "Adjudication dismissed")
      return "Dismissed";
    return null;
  }
}
