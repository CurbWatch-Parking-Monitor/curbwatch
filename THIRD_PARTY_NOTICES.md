# Third-party components and data

CurbWatch's software license covers its original code. Third-party components and municipal datasets retain their own terms.

The developer reference bundles [Scalar API Reference](https://github.com/scalar/scalar), copyright 2023–present Scalar, under the MIT license. The backend image serves the bundled license at `/static/scalar/LICENSE.txt`.

The Angular app overlays municipal parking data on a [MapLibre GL JS](https://github.com/maplibre/maplibre-gl-js) map. The online basemap uses [OpenFreeMap](https://openfreemap.org/) vector tiles, [© OpenMapTiles](https://www.openmaptiles.org/) and data [© OpenStreetMap contributors](https://www.openstreetmap.org/copyright) under the [Open Database License 1.0](https://opendatacommons.org/licenses/odbl/1-0/). CurbWatch supplies the [light and dark styles](web/src/basemap.ts).

The bundled maps provide fallback context. The [Syracuse context layer](web/public/syracuse-context.json) contains modified [© OpenStreetMap contributors](https://www.openstreetmap.org/copyright) data under the [Open Database License 1.0](https://opendatacommons.org/licenses/odbl/1-0/). The separate JSON database is downloadable at `/syracuse-context.json`. [This script](web/scripts/context.mjs) documents the bounds, rounding and feature selection.

The [regional map](web/public/region.json) uses [public-domain Natural Earth](https://www.naturalearthdata.com/about/terms-of-use/) geography at 1:10 million scale. The [overview script](web/scripts/region.py) clips and simplifies the geography and adds street lines from the Boulder, Buffalo, Colorado Springs, Denver, DC and New York City datasets listed below.

The scanner uses [Tesseract.js](https://github.com/naptha/tesseract.js), its WebAssembly core and [English training data](https://github.com/tesseract-ocr/tessdata_best) under Apache 2.0. The web build includes package licenses in `/licenses/` and bundles the Angular dependency notices as `/licenses/3rdpartylicenses.txt` in the Docker image.

The website bundles Inter under the [SIL Open Font License 1.1](landing/fonts/Inter.txt). The interactive demo uses aggregate counts from [City of Syracuse Open Data](https://services6.arcgis.com/bdPqSfflsdgFRVVM/ArcGIS/rest/services/Parking_Violations_2023_Present/FeatureServer/0) via the [iPhone snapshot](ios/CurbWatch/Resources/syracuse-risk.json). Its street map is illustrative.

Boulder and Colorado Springs use U.S. Census Bureau 2026 TIGER/Line [edges](https://www2.census.gov/geo/tiger/TIGER2026/EDGES/) and [places](https://www2.census.gov/geo/tiger/TIGER2026/PLACE/). The [generator](backend/seeds/colorado.py) selects named, addressed street segments in Boulder and El Paso counties and clips them to municipal boundaries.

The Denver map uses the City and County of Denver’s [street centerlines](https://www.arcgis.com/home/item.html?id=8174a75527d0464fa49d24be32646bb1), [street sweeping schedules](https://www.arcgis.com/home/item.html?id=7d8b51c3026c47718e1cecb6385758c8) and [citations issued](https://www.arcgis.com/home/item.html?id=cf9bfe7b0a5d466baeef5419cbe735e6). CurbWatch matches streets to sweeping areas and reports annual citywide totals by type. Denver provides its data as is for informational use. See each source for terms and limitations.

The Bethesda map uses Montgomery County [DOT Parking Tickets](https://data.montgomerycountymd.gov/d/uyb2-cfmc), [street centerlines](https://data.montgomerycountymd.gov/d/9fzp-duv8) and [urban district boundaries](https://data.montgomerycountymd.gov/d/wqcs-ewvy). CurbWatch matches block addresses and calculates weekday counts. The [Bethesda map script](web/scripts/bethesda.py) also converts county street centerlines in ZIP codes 20814, 20815, 20816 and 20817 into a [background road map](web/public/bethesda-context.json) without ticket data.

The Buffalo map uses City of Buffalo [Parking Summonses](https://data.buffalony.gov/Transportation/Parking-Summonses/yvvn-sykd) and [Highways and Roadways](https://data.buffalony.gov/Infrastructure/Highways-and-Roadways/dbwm-jgtt) from OpenData Buffalo. CurbWatch matches street segments and computes historical activity. The public map contains no license plates or payment outcomes.

The bundled Washington, DC map uses Open Data DC [parking violations](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Violations_Parking_2026/MapServer), [Master Address Repository blocks and addresses](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Location_WebMercator/FeatureServer) and [DDOT street centerlines](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_APPS/DDOT_TOPS/MapServer/5). CurbWatch computes the matches and historical activity estimates.

For the dependencies, map attribution and data sources of the retired self-hosted edition, see the [v0.4.0 notices](https://github.com/DEADSEC-SECURITY/curbwatch/blob/v0.4.0/THIRD_PARTY_NOTICES.md).

The New York City map uses NYC Open Data [FY 2026](https://data.cityofnewyork.us/d/9mwx-gamw) and [FY 2027](https://data.cityofnewyork.us/d/pvqr-7yc4) Department of Finance issuances and [NYC Centerline](https://data.cityofnewyork.us/d/inkn-q76z). CurbWatch filters and aggregates the records by physical street segment. Optional monitoring uses [Open Parking and Camera Violations](https://data.cityofnewyork.us/d/nc67-uf89). See the [NYC Open Data terms](https://opendata.cityofnewyork.us/overview/#termsofuse).
