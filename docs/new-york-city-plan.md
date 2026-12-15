# New York City support for CurbWatch

## Implementation results

The default NYC map covers October 2, 2025 through September 30, 2026. The importer read 15,891,258 issuance rows and 122,360 Centerline records. It retained 99,359 street segments and placed 6,788,044 of 9,029,038 eligible parking events (75.2%). All five boroughs had eligible records on each of the 364 dates. October failed the completeness check.

| Borough | Eligible | Placed | Placement rate |
| --- | ---: | ---: | ---: |
| Manhattan | 3,699,329 | 2,907,101 | 78.6% |
| Bronx | 1,046,885 | 761,228 | 72.7% |
| Brooklyn | 2,214,689 | 1,776,017 | 80.2% |
| Queens | 1,899,730 | 1,250,185 | 65.8% |
| Staten Island | 123,860 | 93,513 | 75.5% |
| Unknown borough | 44,545 | 0 | 0% |

The placement rate measures the share of eligible records assigned to segments. It does not establish positional accuracy. Of the matches, 6,762,536 used a street code and address range, 20,020 used cross streets and 5,488 used a unique street name and address range. The largest gap was 1,804,301 records without a matching range. The September spot check reviewed at least 25 address-to-segment results per borough across the three methods. It found no obvious street or borough conflicts in the sample. No independent ground-truth coordinates were available for that check.

The full recheck verified source counts and revisions and reproduced the entire aggregate after normalizing the generation timestamp. The cached rebuild with online verification took about 145 seconds on the development machine. The initial aggregation peaked near 852 MiB before Django import. Compressed map inputs used about 217 MiB. Database import, network time and machine size affect production sizing. The bundled aggregate is about 10 MiB and contains no plate or summons identifiers. The [incremental importer](../backend/README.md#full-public-history) loads all fiscal files from FY 2014 onward in resumable batches, retains parking summonses in PostgreSQL and reuses monthly activity totals. The 52-week window applies to the map only. The original audit timings above cover aggregate generation alone.

The [backend guide](../backend/README.md#new-york-city) describes the map and ticket monitoring, both enabled by default. The iPhone integration uses the existing Nearby streets setting and the account’s enrolled vehicles. The [iOS test guide](../ios/README.md#new-york-city) lists simulation points. Synthetic checks cover exact registration matches, partial responses, account boundaries, delayed updates and notification deduplication. The remaining live validation work is to verify an authorized vehicle across two Sunday releases, test device delivery, and run the native build and simulations. No real vehicle was queried during development.

## Original release plan

Plan prepared December 13, 2026. Scope is all five boroughs under `us-ny-new-york-city`, displayed as **New York City, NY** in `America/New_York`. Keep Syracuse separate even when the vehicle is registered in New York.

**Recommendation.** Start with a plate-monitoring pilot against NYC Open Data and a parallel street placement audit. Publish the validated map by default alongside Syracuse and DC. Verify match quality and publication delays with authorized vehicles. Drivers should see when NYC last published data and when CurbWatch last checked it.

## What drivers can expect

| Feature | Proposed behavior | Evidence |
| --- | --- | --- |
| New parking tickets | Notify enrolled users when an exact match first appears in a new release. Expect weekly publication. | The [DOF publication schedule](https://catalog.data.gov/dataset/open-parking-and-camera-violations) places new and open violations on Sunday. The dataset's general daily label also covers changes to older tickets. |
| Status and balance changes | Check after a new release, normally Tuesday through Sunday. Keep unknown amounts distinct from zero. | [Open Parking and Camera Violations](https://data.cityofnewyork.us/d/nc67-uf89) includes plate, state, license type, summons, amounts and status. Written-off records can have blank financial fields. |
| Manual verification | Open the [official lookup](https://nycserv.nyc.gov/NYCServWeb/PVO_Search.jsp) without sending any saved identifiers. | [NYC311](https://portal.311.nyc.gov/article/?kanumber=KA-02057) gives typical posting windows of up to five business days for printed tickets and 10–14 days for handwritten ones. |
| Nearby Streets, planned stays and saved parking | Show 52 weeks of parking activity through the latest verified date. Refresh after monthly releases. | Use the [FY 2026](https://data.cityofnewyork.us/d/9mwx-gamw) and [FY 2027](https://data.cityofnewyork.us/d/pvqr-7yc4) issuance files with [NYC Centerline](https://data.cityofnewyork.us/d/inkn-q76z). [Issuance files](https://catalog.data.gov/dataset/parking-violations-issued-fiscal-year-2026) do not track subsequent payments or dismissals. |

No verified public source supports hourly discovery of newly issued NYC tickets. The first version uses published data directly and needs no payment portal integration. A future hourly product needs a separately verified, faster source.

## Findings from the public data

I queried dataset metadata and aggregate counts. No personal plate searches were performed. Counts are observations from December 13 and can change with backfills.

- **Provisional map window** spans October 2, 2025 through September 30, 2026. Filtering both fiscal files to that same date range returned 11,119,076 and 4,772,182 rows respectively. The combined 15,891,258 rows include nonparking violations and possible duplicates. This is the volume to process before filtering.
- **Fiscal overlap matters.** The FY 2027 file had 4,116,869 July–September rows. Another 655,313 rows fell within the candidate window before July 1. Filtering each file to its nominal fiscal year would lose possible late postings. Reconcile both files by summons and verify conflicts.
- **October is incomplete.** The FY 2027 export included 1,083,840 October rows but only 30 distinct dates. Daily counts for October 27–31 were 46,063, 1,964, 3,377, 22 and zero. November had 12 rows and December five. Another 491 rows had issue dates on or after July 1, 2027. Never derive coverage from the maximum issue date.
- **Parking classification matters.** In October alone, 282,406 rows carried code 36, school-zone speeding. Use the [DOF violation definitions](https://www.nyc.gov/site/finance/vehicles/services-violation-codes.page) to define eligible parking offenses. Separate camera and other nonparking records before calculating coverage or hourly activity. Keep unfamiliar codes out of the map pending review.
- **Geometry is available.** Centerline returned 122,360 segments across the five boroughs. It supplies borough, street, address ranges on both sides, physical IDs and line geometry. Counts alone cannot establish street placement accuracy.

## 1. Prove plate monitoring first

1. Build a read-only `audit_nyc` command and a Socrata reader under [providers](../backend/core/providers/). Test queries with synthetic fixtures, then with explicitly authorized test vehicles and known summonses. Verify a new release and a status change against the driver's records. Measure actual posting lag, pagination, response time and throttling over at least two Sunday releases. Report only aggregate metrics.
2. Require consent, plate, registration state and NYC license type for enrollment. Validate type codes against the source and support only combinations with reliable matching. Reject partial matches, placeholder values and ambiguous identifiers. Test punctuation, leading zeros and similar plates across jurisdictions. Query the finance feed using only the enrolled identity and necessary fields. Keep plates, URLs containing them, ticket images and raw payloads out of logs and monitoring.
3. Treat the summons number as an opaque string. Use the finance feed directly for balances. Where needed, match an issuance record by summons and verify the vehicle fields before enriching the ticket. Missing issuance data must not delay a confirmed new parking ticket. Quarantine uncertain offense types. Never infer payment from disappearance, an empty result, a blank amount or a failed query.
4. Use the existing first-success baseline in [tasks.py](../backend/core/tasks.py). Require a complete, consistent response before advancing it. Later releases should generate one alert per new summons or meaningful status change. Define balance-only notifications separately. Prevent duplicate alerts on retries and backfills.
5. Add a nullable NYC license type to [Vehicle](../backend/core/models.py), extend enrollment uniqueness and [validation](../backend/core/private.py), and pass the type to the NYC checker. Migrate existing enrollments without changing their behavior. Test the database's uniqueness rules for absent types. The current checker receives plate and state only.
6. Add per-city scheduling. Check publication metadata once per city and queue eligible vehicles after a release with bounded concurrency, retries and a periodic reconciliation check. Preserve hourly scheduling elsewhere. Expose the last source update, last successful check and delayed coverage in the API. Require driver confirmation and the NYC registration type at enrollment.

## 2. Validate placement and build the map

1. Start with September in all five boroughs. Read only the required issue, summons, violation, borough, street, address and time fields. Omit plates and vehicle details from public map storage. Verify date formats, AM/PM, noon, midnight, daylight saving transitions, borough aliases and street codes. Test whether the issue codes and Centerline street codes actually correspond before joining them.
2. Match by borough, normalized street, address range and parity. Preserve Queens hyphenated addresses, numbered streets, directional prefixes and duplicate names in different boroughs. Use cross streets only when they identify one segment. Reject ties. Preserve multipart geometry. Report coverage by borough and rule, including unresolved and conflicting records.
3. [Current map keys](../backend/core/snapshots.py) use city, street name and number. Audit collisions before publishing. Include borough in the display label and use a stable segment identifier for blocks that share a number. If needed, extend validation to accept an explicit source key while preserving existing Syracuse and DC keys. Test saved stays across geometry revisions.
4. Expand to the provisional 52 weeks. Check daily counts by borough and offense class, source revisions before and after paging, and overlap across adjoining fiscal files. Stage a complete union before replacing active records. The [archive merge](../backend/core/archive.py) retires missing records only inside the verified ranges. Benchmark memory, disk, initial load and refresh against the 35-minute worker claim. If needed, implement a scoped merge or renewable claims before scheduling.
5. Build and validate the v1 aggregate using the existing weekday-hour masks. Count each ticket in totals and each comparable hour only once per date. Omit unsupported fines. Publish atomically, retaining the previous map on any failure. Package a compressed aggregate for default backend startup with `--if-empty`. Verify startup without external downloads and an upgrade with existing city records.

## 3. Integrate and release

- **Backend dependency.** The enrollment model requires a published city. Run the monitoring audit independently first. Offer monitoring by default once the NYC map is registered. Avoid a fake or empty map to unlock enrollment.
- **iPhone.** Use [Nearby Streets](../backend/core/nearby.py) with the 250-block limit, borough labels and actual reporting dates. Update [Monitoring](../ios/CurbWatch/Views/MonitoringView.swift) and Vehicles to use the issuing city, plate type and source cadence. Keep the Syracuse offline map and existing subscriptions intact. Avoid mapping NYC status text to Syracuse payment codes.
- **Proposed release gates.** Review at least 25 placements per borough across matching methods. Investigate every wrong-borough result. Require a continuous validated window, no cross-vehicle alerts in the test set, identical totals on repeated imports, no duplicate notifications, and successful recovery from a partial release. Report measured coverage separately for every borough before enabling it.
- **Regression and rollback.** Run `sh backend/test.sh`, the [iOS checks](../ios/README.md#pull-request-checks) and location simulations in each borough, at city boundaries, in Syracuse and in DC. Verify switching cities and saved stays. Retry delayed publications on the next scheduled check. Keep the last validated map and saved stays.

**The first deliverable** is a read-only report on exact plate matching, release lag, September placement quality by borough and estimated infrastructure cost. Use it to decide which monitoring and map features are ready for a pilot.
