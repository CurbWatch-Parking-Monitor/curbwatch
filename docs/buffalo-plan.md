# Buffalo, NY integration

CurbWatch serves the **Buffalo, NY** street activity map under `us-ny-buffalo` in `America/New_York`. The web and iPhone clients use Nearby streets and the returned block keys. Buffalo follows the existing global monitoring setting and runs by default. Ticket details still need verification against a positive response.

## Public data and map coverage

[Parking Summonses](https://data.buffalony.gov/Transportation/Parking-Summonses/yvvn-sykd) provides issuance records. The state field describes the violation location. There are no plates, balances or payment outcomes. [Highways and Roadways](https://data.buffalony.gov/Infrastructure/Highways-and-Roadways/dbwm-jgtt) provides street geometry and address ranges. The [source reader](../backend/core/providers/buffalo_source.py) uses the public Socrata API for both datasets.

Checks on December 14, 2026 used the last closed month in Buffalo. Later corrections can change the counts.

| Period or input | Result |
| --- | --- |
| January 2007 through November 2026 | A full download verified 3,108,201 unique summons numbers against the city’s daily counts on 7,256 dates. Only the aggregate map ships with the app. |
| December 2, 2025 through November 30, 2026 | The 52-week download contained 153,378 distinct summonses on 364 dates. |
| September 17 through October 7, 2026 | [All 11,682 summonses lacked coordinates](https://data.buffalony.gov/resource/yvvn-sykd.json?%24select=count%28%2A%29%2Ccount%28latitude%29%2Ccount%28longitude%29&%24where=summdt%20%3E%3D%20%272026-09-17%27%20AND%20summdt%20%3C%20%272026-10-08%27). Counting these dates as quiet would understate activity. |
| Street inventory | 11,897 road features yielded 8,596 active segments with a usable Buffalo-side address range. |
| Bundled map, October 13 through November 30, 2026 | 19,351 of 23,820 summonses (81.2%) matched a block across all nine council districts. Weekly coverage ranged from 78.9% to 82.6%. Seven weeks give limited seasonal context. |

[Placement](../backend/core/providers/buffalo.py) requires a valid local hour, a unique segment by street, house number and parity, and a reported point within 40 metres of that segment. A separate geometry check covered 12 placements per district. That checks the matching logic but cannot establish the accuracy of the city's original address. The seven-week sample excluded 2,993 conflicting points, 904 unmatched addresses, 417 ambiguous matches, 87 invalid times and 68 invalid numbers.

The map counts each summons and marks a given weekday-hour only once per date on each segment. Alternate parking and winter bus routes have distinct categories. Map responses omit summons numbers and fines. Missing activity is insufficient evidence of safe parking.

## Import and validation

Compose loads [the bundled map](../backend/seeds/buffalo.json.gz) at startup only if the city is absent. Check downtown at 42.890, −78.874. The map covers up to 52 consecutive whole weeks ending on the last day of the previous month. The window can grow as the coordinate gap ages out or the city repairs it.

~~~sh
docker compose exec imports python manage.py audit_buffalo
docker compose exec imports python manage.py sync_city us-ny-buffalo
~~~

The audit reads the latest 52 weeks and reports source revisions, placement by day, week and district, and exclusion counts without database writes. To regenerate the bundled map from a development environment, run `python manage.py audit_buffalo --write-seed seeds/buffalo.json.gz` in the backend directory.

The first sync backfills the archive from January 2007. Each older calendar year commits with a checkpoint. The last batch includes the years needed for the map. A manual sync continues through all batches. The nightly worker yields between batches and resumes in the next available import window. Size the database, indexes and logs for the full archive. Restart an interrupted import with the same command.

Subsequent syncs compare source revisions, daily counts and coordinate availability. They revisit changed historical years and the last closed month, extending the recent download back to the first changed day. Use `--full` for corrections that leave counts unchanged. A failed batch leaves the last validated map available. Publication requires complete daily inventory for the recent year, at least four usable weeks, a placement each day, at least 70% placement in each week, and no regression in coverage dates or duration.

## Plate lookup and automatic ticket alerts

[Buffalo Parking Enforcement](https://www.buffalony.gov/485/Parking-Enforcement-Division) links directly to [BuffaloNYBillPay’s parking form](https://buffalo-ny-payments.mobilgov.com/form/parking). The [worker](../backend/core/providers/buffalo_portal.py) makes two HTTPS requests per lookup.

1. It starts a fresh PayIt session with `POST /accounts/guest` on `8443-app.mobilgov.com`. This request contains the Buffalo app name and sign-up origin. It sends no registration, device fingerprint or existing credentials. The worker checks the token and its expiration time in Unix milliseconds.
2. It sends the token in the `Authorization` header of a single POST to the saved parking query on `service-api.payitgov.com`. Only this request contains `variables.licensePlate` and `variables.licenseState`. The client follows no redirects and closes after the check. Each lookup gets a new token without launching a browser or persisting a session.

The worker verifies the saved query ID, the echoed registration and `response.data.IntegrationQuery.BuffaloNyParkingQuery.citations`. A failed request, a GraphQL error, a mismatched registration or a missing array cannot establish an empty result.

On December 14, 2026 a live end-to-end check received HTTP 200 for guest sign-in and the saved plate query. The query ID and registration matched and the citations array was empty. The first positive response still needs verification.

Keep credentials, identifying values and raw HAR files out of source, fixtures and telemetry. The Access and interference section of [PayIt's terms](https://payitgov.com/terms-of-use/) requires written consent for automated data collection. We requested API access, test data and approval for one-time and recurring searches. Provider approval remains pending.

New confirmed garage saves include Buffalo. Existing drivers can add it from Ticket monitoring or confirm a new garage save. The first complete check establishes a baseline. A missing ticket never establishes payment. The worker retains prior tickets on an unrecognized result and retries the check.

A matching nonempty array establishes the number of citations before parsing individual fields. The positive examples in [the tests](../backend/core/tests/test_buffalo_portal.py) are synthetic. With backend Sentry configured, an unfamiliar positive emits `BUFFALO_TICKET_PARSE_FAILED` and a first complete positive emits `BUFFALO_TICKET_PARSE_SUCCESS`. Both Buffalo events use error severity to flag samples for review. The [staff review filter](../backend/README.md#ticket-parser-verification) can identify a matching enrollment locally for 24 hours. Ask the driver for permission before testing and use fictional values to reproduce the confirmed field layout.

Run `sh backend/test.sh` from the repository root for the isolated Compose tests, including offline tests of guest authentication, query submission and citation parsing.
