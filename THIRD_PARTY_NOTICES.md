# Third-party components and data

CurbWatch's software license covers its original code. Third-party components and municipal datasets retain their own terms.

The developer reference bundles [Scalar API Reference](https://github.com/scalar/scalar), copyright 2023–present Scalar, under the MIT license. The backend image serves the bundled license at `/static/scalar/LICENSE.txt`.

The Angular app uses the same municipal snapshots as iOS. [MapLibre GL JS](https://github.com/maplibre/maplibre-gl-js) provides camera and map controls. The [Syracuse context layer](web/public/syracuse-context.json) contains modified [© OpenStreetMap contributors](https://www.openstreetmap.org/copyright) data under the [Open Database License 1.0](https://opendatacommons.org/licenses/odbl/1-0/). The separate JSON database is downloadable at `/syracuse-context.json`. [This script](web/scripts/context.mjs) documents the bounds, rounding and feature selection.

The scanner uses [Tesseract.js](https://github.com/naptha/tesseract.js), its WebAssembly core and [English training data](https://github.com/tesseract-ocr/tessdata_best) under Apache 2.0. The web build includes package licenses in `/licenses/` and bundles the Angular dependency notices as `/licenses/3rdpartylicenses.txt` in the Docker image.

The website bundles Inter under the [SIL Open Font License 1.1](landing/fonts/Inter.txt). The interactive demo uses aggregate counts from [City of Syracuse Open Data](https://services6.arcgis.com/bdPqSfflsdgFRVVM/ArcGIS/rest/services/Parking_Violations_2023_Present/FeatureServer/0) via the [iPhone snapshot](ios/CurbWatch/Resources/syracuse-risk.json). Its street map is illustrative.

For the dependencies, map attribution and data sources of the retired self-hosted edition, see the [v0.4.0 notices](https://github.com/DEADSEC-SECURITY/curbwatch/blob/v0.4.0/THIRD_PARTY_NOTICES.md).
