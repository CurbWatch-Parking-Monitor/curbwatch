# Bethesda and Maryland parking coverage

CurbWatch implementation and coverage audit · December 14, 2026

**Downtown Bethesda is the first Maryland map.** The [county importer](../backend/core/providers/montgomery_source.py) archives the complete published fiscal year under `us-md-montgomery-county`. The [map](../backend/core/providers/montgomery.py) shows matched street activity by block and weekday. See the [operator guide](../backend/README.md#montgomery-county-maryland) for sync and ticket verification.

The latest release covers 119 mapped blocks. The [block counts](bethesda-blocks.csv) include 24,402 likely street citations on 74 numbered blocks across 27 streets. They cover July 1, 2025 through June 30, 2026. The counts measure tickets issued. The county does not report how many vehicles parked on each block or for how long.

The most citations in this sample were on the 4900 block of Fairmont Avenue (1,594), the 7200 block of Woodmont Avenue (1,501) and the 4900 block of Elm Street (1,222). Bethesda Avenue had 1,241 across three blocks. Counting the nearby Bethesda–Elm Garage as street activity would have added over 11,000 tickets to that street alone.

## Where the data fits

| CurbWatch feature | Finding |
| --- | --- |
| Historical street activity | Show dated block totals, weekday counts and violation categories. Label unobserved streets as unknown. There were records on 297 dates in the selected division, with none on Sundays. A zero in the CSV means no matched citations in this extract. |
| Hourly activity and planned stays | Hold for corrected times. All 203,545 county timestamps have an hour from 1 through 12. There is no separate AM/PM field. Even the rush-hour category has 2,173 records at hour 3. The [hourly model](../backend/core/providers/rollups.py) requires 168 distinct weekday and hour combinations. Guessing or duplicating hours distorts the result. The [v2 validator](../backend/core/snapshots.py) requires exactly seven weekday counts per block, no hourly slots and zero comparable weeks. Parking timers remain available. |
| Vehicle monitoring | The [county portal](https://wmq.etimspayments.com/pbw/include/montgomery/input.jsp) accepts state and plate or a ticket number and warns that new tickets can take seven days to appear. An authorized lookup verified the explicit zero-balance response. The live positive layout and any county pagination are still unverified. A synthetic 1,001-ticket result exercised the parser, worker and all 21 account pages. The [county checker](../backend/core/providers/montgomery_portal.py) uses the shared DC eTIMS parser and count-only diagnostics. The annual file lacks plate numbers, current balances and dispositions. |
| Garage availability | [County availability](https://catalog.data.gov/dataset/parking-garage-space-availability) joined to the [facility inventory](https://catalog.data.gov/dataset/parking-garage-and-lot-inventory) included Capital Crescent (31) and Bethesda–Elm (57). Both timestamps advanced between reads. Show the observation time and handle stale or missing readings separately from street parking. |

## How the block counts were checked

The [county DOT ticket file](https://catalog.data.gov/dataset/dot-parking-tickets) covers county transportation enforcement in selected districts and permit areas. It updates annually. The July 10, 2026 release contained [203,545 distinct ticket numbers](https://data.montgomerycountymd.gov/resource/uyb2-cfmc.json?%24select=count%28%2A%29%2Ccount%28distinct%20ticket_number%29%2Cmin%28date_time%29%2Cmax%28date_time%29). The [hour distribution](https://data.montgomerycountymd.gov/resource/uyb2-cfmc.json?%24select=date_extract_hh%28date_time%29%20as%20hour%2Ccount%28%2A%29%20as%20n&%24group=date_extract_hh%28date_time%29&%24order=hour) is a useful first check on future releases.

The county does not define the division codes in the ticket field descriptions. I used `02` and its unpadded variant `2` as a proxy. Of 34,906 citations with location prefixes for the nine garages in the Bethesda inventory, 34,870 were in `02`. I also checked each street against the [Bethesda Urban District](https://data.montgomerycountymd.gov/d/wqcs-ewvy). This service area covers downtown, and the sample cannot establish coverage across every Bethesda neighborhood or North Bethesda.

| Division sample | Citations |
| --- | ---: |
| Garage locations beginning with G and a number | 34,891 |
| Lot locations beginning with L and a number or LOT | 7,870 |
| Missing street number or off-street violation description | 54 |
| No exact matching street and numbered block in the district | 2,369 |
| Street and block matched but address outside the available ranges | 287 |
| Matched to a numbered block | 24,402 |
| **Total** | **69,873** |

I grouped the [ticket records](https://data.montgomerycountymd.gov/d/uyb2-cfmc) by location, violation description and weekday. I compared the totals with a separate query grouped by division, location and violation. Both returned identical counts after combining the two division codes. The CSV contains only aggregate counts. The expired-meter column is a subset of the issued total.

I used [county street centerlines](https://catalog.data.gov/dataset/street-centerline-be950) with either side in ZIP codes 20814, 20815, 20816 or 20817. A segment qualified when its midpoint fell inside the district and at least one side had a positive address range within a single hundred. The full street name had to match `istreet` and the reported number had to fall inside a qualifying range. I combined segments by name and hundred block, without assigning a curb side. This placed 90.2% of 27,058 candidate citations. This measures the match rate. It cannot establish that every address was entered correctly or exclude all unmarked facilities.

## Expanding coverage

I compared the archived records to the [urban district boundaries](https://data.montgomerycountymd.gov/d/wqcs-ewvy) and county centerlines in ZIP codes 20901, 20902, 20910, 20912, 20815 and 20895. These are preliminary matches. The division assignments come from street and facility names and need confirmation. The denominator excludes garage, lot, off-street and unaddressed records.

| Candidate | Assumed division | All records | Matched / candidate | Match rate | Observed blocks | Streets |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Wheaton | 04 or 4 | 15,855 | 7,397 / 8,092 | 91.4% | 24 | 13 |
| Friendship Heights | 10 | 876 | 840 / 873 | 96.2% | 6 | 3 |
| Silver Spring | 03 or 3 | 91,083 | 27,259 / 42,124 | 64.7% | 71 | 29 |

**Wheaton is the best next pilot** given its volume and match rate. Friendship Heights has fewer blocks. Silver Spring would need a closer look at 10,111 unmatched addresses and 4,754 outside the published address ranges. Its match rate falls below the 70% minimum used by the Bethesda importer. North Bethesda is absent from this set of district polygons. None of these additional areas are enabled on the street map. All their tickets in the county feed are already in the archive.

1. Ask [the county data team](https://www3.montgomerycountymd.gov/311/SolutionView.aspx?AspxAutoDetectCookieSupport=1&SolutionId=1-217B2Q) for local 24-hour timestamps or explicit AM/PM values, the division code list, and a way to distinguish facilities from streets. Request a more frequent release for recent activity. No request has been sent.
2. Before expanding, verify district codes and use separate per-district coverage checks. Keep public imports independent of consent for vehicle checks.
3. Evaluate public data by issuing agency. A Maryland registration alone does not identify the issuer.

## Public citation archives

Reviewed December 17, 2026. The [state catalog](https://opendata.maryland.gov/) and ArcGIS search did not turn up a statewide parking citation export. [Maryland Courts](https://www.mdcourts.gov/dashboard/about) counts requests for trial in its parking and red-light figures. Those reports cannot establish how many parking citations were issued on a block.

| Issuer | Public data reviewed | Import result |
| --- | --- | --- |
| Baltimore City | [Finance citations](https://services1.arcgis.com/UWYHeuuJISiGmgXx/arcgis/rest/services/Finance_Parking_Fines/FeatureServer/0) and [street centerlines](https://baltegis.baltimorecity.gov/mapping/rest/services/Address_Points/Street_Centerline_Native/FeatureServer/0) | Full archive and nightly refresh. See [import details](../backend/README.md#baltimore-city-public-archive). |
| Prince George’s County | [Revenue Authority](https://www.princegeorgescountymd.gov/departments-offices/revenue-authority/parking-violations) and [open data](https://data.princegeorgescountymd.gov/) | Individual tickets and payments. No bulk citation export found. |
| Howard County | [Finance](https://www.howardcountymd.gov/finance/citations-tickets-red-light-school-bus-and-speeding) and [open data](https://opendata.howardcountymd.gov/) | Individual tickets and payments. No bulk citation export found. |
| Frederick | [City FAQs](https://cityoffrederickmd.gov/1873/Parking-FAQs) and [state code enforcement data](https://opendata.maryland.gov/dataset/City-of-Frederick-Code-Enforcement-Violations/fqwk-5r78) | The discontinued 2014 code enforcement file does not establish a parking citation archive. |
| Annapolis | [Parking citations](https://annapolis.gov/2043/Parking-Citations) | Individual payment and dispute instructions. No bulk export found. |
| Greenbelt | [Parking enforcement](https://www.greenbeltmd.gov/490/Parking-Enforcement) | Enforcement information. No bulk export found. |
| Hyattsville | [Police report](https://www.hyattsville.org/DocumentCenter/View/9442/2024-HPD-Annual-Report#page=18) and [parking fines](https://www.hyattsville.org/899/Parking-Fines-Paying-Citations-Towed-Veh) | Annual aggregate counts and individual payments. No citation rows found. |
| Laurel | [Parking enforcement](https://www.laurelmd.gov/447/Parking-Enforcement) | Enforcement information and ticket services. No bulk export found. |

For the seven remaining issuers, the next source to request from each agency is a recurring public export. Suggested request wording follows.

> Please provide an existing machine-readable export of parking citations issued by your agency, including historical records and any ongoing public download or API. Please include a stable citation identifier, local issue date and time with time zone, street block or intersection, parking violation code and description, and fine amount if available. Please exclude vehicle registrations, VINs, names, contact details, payment information and free-text notes. If the file includes moving or camera violations, please include a code dictionary so we can exclude them. How often is the file refreshed, and how are corrections or withdrawals represented?

## Monitoring by issuer

The seven Passport issuers below have street maps from the [2026 Census TIGER/Line files](https://www2.census.gov/geo/tiger/TIGER2026/). No public archive of individual parking citations was verified for these issuers. Their streets appear in gray, with no activity estimate. Private checks never supply public map data. Full imports and block recomputation skip these issuers.

The [Maryland directory](maryland-coverage.csv) covers the 23 counties and 157 incorporated municipalities listed by the [Maryland Manual](https://www.msa.maryland.gov/msa/mdmanual/01glance/html/munic.html). Baltimore City is counted once. Towns spanning county lines have one row each. Bethesda uses Montgomery County. Frederick and Baltimore city records are separate from their namesake counties. County monitoring does not imply coverage of independently issued municipal tickets.

The directory records the source review, separate from the deployment’s enabled issuers. A manual link may lead to parking information or a payment form. Neither establishes an hourly feed. An incomplete review or missing feed means no automated service has been verified for that issuer. The [MVA jurisdiction listing](https://mva.maryland.gov/media/542/download?inline=) also covers campuses and traffic enforcement, so a listing alone is insufficient for automatic enrollment.

| Issuer | Public portal | Monitoring status |
| --- | --- | --- |
| Montgomery County | [eTIMS](https://wmq.etimspayments.com/pbw/include/montgomery/input.jsp) | Hourly by default. The map covers downtown Bethesda. |
| Baltimore City | [Finance](https://pay.baltimorecity.gov/parkingfines/) | Hourly by default against published parking records. The public archive supplies a separate 52-week map. |
| Prince George’s County | [Passport](https://princegeorgescountymd.rmcpay.com/) | Separate consent, operator 1420. |
| City of Frederick | [Passport](https://frederickmd.rmcpay.com/) | Separate consent, operator 1363. |
| Annapolis | [Passport](https://annapolisparking.rmcpay.com/) | Separate consent and tenant verification. |
| Howard County | [Passport](https://howardcountymd.rmcpay.com/) | Separate consent and tenant verification. |
| Greenbelt | [Passport](https://greenbeltmd.rmcpay.com/) | Separate consent and tenant verification. |
| Hyattsville | [Passport](https://hyattsville.rmcpay.com/) | Separate consent and tenant verification. |
| Laurel | [Passport](https://laurelmd.rmcpay.com/) | Separate consent and tenant verification. |

[Operator instructions and validation limits](../backend/README.md#passport-rmc) apply separately to each Passport issuer. No production ticket search was run against Passport during this review.
