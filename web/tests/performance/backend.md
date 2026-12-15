# Web overview performance

The overview endpoint returns every intersecting street, grouped into five activity levels. PostgreSQL reads the hourly masks, aligns overnight hours, counts distinct ticketed dates and concatenates the projected paths. Python receives up to five strings. PostGIS checks intersections on the original geography for streets near the boundary, including those crossing the view with both endpoints outside.

## Views that differ between users

Run [the NYC profile](../../README.md#nyc-map-performance-tests) with the bundled seed. This table uses the median of three runs after warmup, rotating the order of the methods. Times include database work and Django JSON rendering. They exclude authentication, compression, transport and browser drawing. The PostGIS column bypasses the Redis layer cache. Both methods produced the same paths in each color group, allowing for different drawing order.

| NYC view | Blocks | Python | Python with scoring skipped | PostGIS |
|---|---:|---:|---:|---:|
| Desktop, zoom 12.25 | 40,332 | 451 ms | 419 ms | 101 ms |
| Desktop, zoom 10.25 | 99,359 | 887 ms | 791 ms | 235 ms |
| Phone, zoom 12.25 | 10,666 | 132 ms | 128 ms | 56 ms |
| Phone, zoom 10.25 | 84,601 | 848 ms | 824 ms | 265 ms |

The phone rows use the bounds for a 390 × 844 screen. These are server times. The application process used 176.5 ms of CPU for the 40,332-block Python run and 7.3 ms for PostGIS. That measure excludes database CPU. The first request on a worker also computes each city's public street extent once per revision.

Two prototypes helped choose the implementation.

- A release-mode Rust library called once per batch from Python via ctypes read SVG and JSON masks and grouped paths. On the same 40,332-block scene, the original handler took 475 ms, raw rows with Python scoring took 259 ms, Rust took 162 ms and a direct SQL prototype took 112 ms. For all 99,359 blocks Rust took 304 ms and SQL took 277 ms. These were separate three-run medians before the final spatial shortcuts. Rust still needed to transfer block histories out of PostgreSQL. The shipped path needs no native extension.
- Caching fixed 0.025° interior cells plus exact edge queries took 72–77 ms on warm overlapping desktop views. Filling cells took 122–254 ms against 108–118 ms for the original SQL prototype. A narrow pan had no complete cells to reuse. Partial requests therefore use the optimized spatial query and create no Redis entries for the map.

## Repeated whole-city views

Use a fresh disposable local web stack with the NYC seed, no mail or push credentials and only the web service and its dependencies running. The test creates four synthetic accounts. From the repository root run the following with the actual loopback port.

```sh
node web/tests/performance/reuse.mjs http://127.0.0.1:8088
```

The script varies all four coordinates across nine views per local time window and checks the paths against the first response. It then issues four simultaneous requests. The HTTP timer includes cookies, the local proxy, API, transfer and Node's gzip decoding. JSON parsing, sorting, visual rendering and internet latency are excluded. Run against fresh Redis for the first two columns.

| Tuesday window | First request | Second request, stores layer | Median of next seven | Four concurrent hits, per request |
|---|---:|---:|---:|---:|
| 10–12 | 308 ms | 302 ms | 26 ms | 42–46 ms |
| 11–13 | 341 ms | 329 ms | 23 ms | 40–45 ms |
| 12–14 | 274 ms | 285 ms | 23 ms | 39–46 ms |

The first whole-city request leaves a ten-minute fingerprint. A second match can store the gzip JSON for 30 minutes. The third and later matches can reuse it. The identity includes city, published revision and the local weekday, start hour and number of hours. Weekday-only and insufficient-history maps are independent of the selected hours. Smaller views never reuse a complete city response. Authentication, CSRF, throttling and private no-store responses still apply.

On a separate local run, fetching cached paths and recompressing each response took 67–85 ms per warm request. Reusing the gzip bytes took 7–10 ms measured inside the Compose network before client decompression. A full NYC layer still transfers about 1.86 MB. Actual user benefit depends on how frequently people view the same city and hours and on their connections.

The eight-slot pool held about 16 MiB in Redis after rotating through 12 repeated NYC windows and then 12 single-use windows. The single-use requests added no layers. Redis reported zero evictions on this isolated 96 MiB instance. The pool can overwrite older layers. A full identity check protects against reusing another layer after a slot is reassigned. Production hit rates and memory pressure from other workloads were not measured.
