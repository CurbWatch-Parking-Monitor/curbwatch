import { Component, Input } from "@angular/core";
import { isPaid, Ticket } from "./store";

@Component({
  selector: "cw-ticket-status",
  host: {
    "[attr.data-standing]": "standing",
    "[attr.title]": "full ? null : ticket.status",
  },
  template: `{{ (!full && standing) || ticket.status || "Unknown" }}`,
})
export class TicketStatus {
  @Input({ required: true }) ticket!: Ticket;
  @Input() full = false;

  // Match the iPhone list. A positive balance takes priority over the city's label.
  get standing() {
    const t = this.ticket;
    if ((t.balance_cents ?? 0) > 0) return "Owed";
    if (isPaid(t)) return "Paid";
    if (t.status_id === 12 || t.status === "Adjudication dismissed")
      return "Dismissed";
    return null;
  }
}
