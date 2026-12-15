# Washington, DC support for CurbWatch

Pilot implementation, December 13, 2026 · Django/PostGIS backend and native iOS app

**Online coverage.** A driver in DC can open Nearby Streets, see historical ticket activity for the correct block and quadrant, plan a stay, save a parking location and open official DMV services. Use `us-dc-washington`, display “Washington, DC” and interpret time in `America/New_York`. Keep the existing Syracuse offline map and vehicle monitoring intact.

**Vehicle alerts.** The [DC DMV lookup](https://prodpci.etimspayments.com/pbw/include/dc_parking/input.jsp?ticketType=P) requires state, plate and CAPTCHA. The public export supplies plate state alone. Optional account monitoring now uses CapSolver for the image CAPTCHA, with explicit driver consent and server-only environment credentials. Both check flags default to enabled. Configure the checks worker as described in the [operator guide](../backend/README.md#private-ticket-checks). Manual lookup and [DC Ticket Alert Service](https://dmv.dc.gov/service/registration-ticket-alert-service-tas) links remain available. Never treat a failed lookup as zero tickets.

## What the source checks established

| Check | Finding and design consequence |
| --- | --- |
| [2025](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Violations_Parking_2025/MapServer) and [2026](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Violations_Parking_2026/MapServer) catalogs | Each listed 12 monthly tables and a boundary layer. October 2026 had 91,548 rows, November had zero and December had one. Table existence or a maximum issue date cannot establish complete coverage. |
| [January](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Violations_Parking_2026/MapServer/0) and [October](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Violations_Parking_2026/MapServer/9) samples | The first 1,000 issue dates in each sample encoded midnight Eastern as 05:00 UTC in January and 04:00 UTC in October. The separate time field included values such as `648`. The tables advertised 2,000 rows per page and no Syracuse-style last edit field. |
| [MAR blocks](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Location_WebMercator/FeatureServer/5), [address points](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Location_WebMercator/FeatureServer/0) and [DDOT centerlines](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_APPS/DDOT_TOPS/MapServer/5) | Of 1,000 October rows, 758 had a MAR ID. Block centroids yielded 442 unique ticket-to-block matches and address points added 280. All 722 matched a centerline via `BLOCKKEY`. This nonrandom sample measured join coverage only. |

## Pilot audit

On December 13, 2026, the importer checked 1,182,828 distinct ticket numbers across 396 days from October 2025 through October 2026. All days had records, with a minimum daily count of 18. There were no missing or duplicate ticket numbers and no invalid times in the map window. The November table was empty and a December placeholder had one record. The latest accepted day was October 31. A release passing these checks can still omit tickets.

**Default coverage.** The backend loads the validated DC map alongside Syracuse on startup. Conflicting and ambiguous placements are excluded. The app displays the reporting dates. Automated DC plate checks default to enabled and can be paused separately from map imports.

| 52-week map from November 2, 2025 through October 31, 2026 | Tickets |
| --- | ---: |
| All outcomes in the window | 1,078,743 |
| MAR block identifier | 944,190 |
| MAR address identifier | 28,401 |
| Unique street and range with explicit quadrant | 2,526 |
| **Mapped across 12,846 available blocks** | **975,117 (90.4%)** |
| Unresolved block ID | 38,323 |
| Street, number or quadrant conflict | 33,299 / 6,343 / 476 |
| No other reliable placement | 25,185 |
| **Excluded from activity** | **103,626** |

The mapped counts were 673,370 NW, 137,953 NE, 95,200 SE and 68,594 SW. Coverage measures the share placed. Placement accuracy requires independent ground truth.

### Placement review

A first pass accepted a street-name mismatch on a ticket without a quadrant. The revised matcher compares parseable street names even when MAR supplies the quadrant. A second review sampled 15 block joins, five address joins and five range matches per quadrant from October 2026, using Python random seed 813 and sorted quadrant and method groups. The 100 sampled ticket texts had no visible street or range conflicts and no conflicting explicit quadrants. Some lacked a full quadrant and some repeated a location. This check cannot verify individual curb positions.

The [street index](../backend/core/providers/washington_dc.py) keeps multipart roads together by block key, checks the DDOT street name and quadrant and carries MAR cross streets into the map. Segments can span several hundred blocks. Separate ranges starting at 1300 and 1350 keep distinct keys. The pilot excluded 666 source keys whose street and range start would collide. Address fallback requires an explicit quadrant and a single possible range, including ranges with no drawable line. The public map contains historical aggregates only.

### Refresh and recovery

Follow the [operator instructions](../backend/README.md#washington-dc). The [source reader](../backend/core/providers/dc_source.py) discovers the closed months by name. It skips leading placeholder tables with fewer than 10,000 rows, checks for gaps back to January 2009 on first sync, and applies the half-median volume check to the latest 13 complete months. Older months are verified against their own published counts. Fresh ticket fetches compare ID inventories before and after paging and repeat the download to compare content hashes. Cached extracts must pass their checksum, current count and calendar checks.

Every accepted release must map at least 70% of the activity window and include all four quadrants. These thresholds are operational choices from the pilot. The verified final day sets the window. Each dated weekday-hour contributes once per week to its activity mask, even if multiple tickets were issued. Unknown violation codes go to Other. The archive retains all outcomes and keeps withdrawn tickets out of subsequent maps.

Startup seeds each missing city from an aggregate without contacting the municipal services. The first sync builds the archive in resumable batches. Later syncs check counts and layer URLs for the latest 13 complete months and any gap since the previous release, reconcile new or changed months, publish atomically and reject older coverage. Use `sync_city us-dc-washington --full` to check same-count corrections. The [integration tests](../backend/core/tests/test_dc.py) exercise failed imports, corrections across months, withdrawals, private enrollment rejection and stable parking keys. The DC snapshot ships with the backend. The offline iPhone map remains Syracuse-only.

### Staging observations

The initial public extracts took about 256 seconds to download and verify. With cached extracts the read-only audit took 31.9 seconds and a fresh PostGIS sync took 128 seconds. A separate run with the final validation rules took 132 seconds to import and 81 seconds for each of two cached refreshes. All three summaries were identical, including the number of retained records and category totals. The disposable database including the Syracuse seed measured 965 MB after import. Timings and sizes will vary with the machine, upstream service and archive size.

At a radius of 1 km, four DC requests returned HTTP 200 in 84–433 ms, including the first cold request. Three hit the 250-block limit. A Syracuse request returned Syracuse, a Virginia point outside coverage returned an empty result, and a Maryland point near the boundary returned streets within DC. This endpoint uses street distance, with no jurisdiction geofence.

The iPhone simulator and unsigned build still need Xcode on macOS. See the [device checks](../ios/README.md#washington-dc).
