import {
  ChangeDetectionStrategy,
  Component,
  Input,
  inject,
} from "@angular/core";
import { FormsModule } from "@angular/forms";
import { BOULDER, DENVER, SPRINGS } from "./risk.ts";
import { Enrolled, Store } from "./store";

const portals = [
  {
    code: DENVER,
    label: "Denver parking tickets",
    hint: "Use a plate, VIN or citation number.",
    url: "https://denvergov.org/Vehicles-Parking/Parking/Tickets-and-Towing/Pay-a-Parking-Ticket",
  },
  {
    code: "aurora",
    label: "Aurora parking tickets",
    url: "https://www.auroragov.org/residents/park_aurora/how_to_pay_a_parking_citation",
  },
  {
    code: BOULDER,
    label: "Boulder street tickets",
    url: "https://boulder.aimsparking.com/tickets/?cmd=search",
    hint: "Enter the ticket number and plate in AIMS.",
  },
  {
    code: BOULDER,
    label: "Boulder downtown garage tickets",
    url: "https://payments.metropolis.io/",
    hint: "For the five city garages, choose Search by license plate and enter the plate and state in Metropolis.",
  },
  {
    code: SPRINGS,
    label: "Colorado Springs parking tickets",
    url: "https://www.ncourt.com/x-press/x-onlinepayments.aspx?juris=936BE52E-C56E-460D-A461-3AF6C25A19FD",
    hint: "Choose License Plate on the court site. Recent tickets may take five days to appear.",
  },
  {
    code: "fort-collins",
    label: "Fort Collins parking tickets",
    url: "https://www.fortcollins.gov/Services/Parking/Pay-Your-Parking-Ticket",
  },
];

@Component({
  selector: "cw-colorado",
  imports: [FormsModule],
  templateUrl: "./colorado.html",
  changeDetection: ChangeDetectionStrategy.Default,
})
export class ColoradoTickets {
  @Input() city = "";
  store = inject(Store);
  springs = SPRINGS;
  vehicles: Enrolled[] = [];
  selected?: Enrolled;
  links = portals;
  checking = false;
  message = "";

  ngOnChanges() {
    this.links = [
      ...portals.filter((p) => p.code === this.city),
      ...portals.filter((p) => p.code !== this.city),
    ];
  }
  async ngOnInit() {
    try {
      const rows = await this.store.pages<Enrolled>("vehicles/");
      // Multiple city enrollments may refer to the same registration.
      const seen = new Set<string>();
      this.vehicles = rows.filter((v) => {
        const key = v.state + ":" + v.plate;
        if (seen.has(key)) return false;
        seen.add(key);
        return true;
      });
      this.selected = this.vehicles[0];
    } catch {
      this.message =
        "Couldn’t load saved plates. Use the links below to check directly.";
    }
  }
  async copyPlate(plate: string) {
    try {
      await navigator.clipboard.writeText(plate);
      this.store.notify("Plate copied.");
    } catch {
      this.store.notify("Couldn’t copy. Enter the plate on the ticket site.");
    }
  }
  async check(vehicle: Enrolled) {
    if (this.checking || vehicle !== this.selected) return;
    this.checking = true;
    this.message = "";
    try {
      const data = await this.store.private<{ result: string }>(
        "vehicles/" + vehicle.id + "/colorado-springs/",
        "POST",
        { confirmed: true },
      );
      this.message =
        data.result === "no_payable_records"
          ? "The court found no payable records for this plate. Recent tickets may be missing."
          : "Check the court site to verify the result. The court searches across states.";
    } catch {
      this.message = "Couldn’t check this plate. Try the court site directly.";
    } finally {
      this.checking = false;
    }
  }
}
