import type { ExpressionSpecification, StyleSpecification } from "maplibre-gl";

export const tileOrigin = "https://tiles.openfreemap.org";

// Use the provider's TileJSON so new planet releases don't require a web build.
// Keep labels off the centerline where the parking canvas paints activity.
export function basemap(dark: boolean): StyleSpecification {
  const land = dark ? "#242a32" : "#f5f3eb";
  const park = dark ? "#203e36" : "#cfe6c0";
  const water = dark ? "#153950" : "#abdaf6";
  const road = dark ? "#47505e" : "#ffffff";
  const major = dark ? "#586273" : "#fffaf0";
  const edge = dark ? "#303741" : "#dddacf";
  const text = dark ? "#e1e7ee" : "#38434c";
  const muted = dark ? "#adbcc8" : "#596773";
  const source = "osm";
  const name: ExpressionSpecification = [
    "coalesce",
    ["get", "name:en"],
    ["get", "name"],
  ];
  const font = ["Noto Sans Regular"];
  const halo = { "text-halo-color": land, "text-halo-width": 1.5 };
  return {
    version: 8,
    sources: { osm: { type: "vector", url: tileOrigin + "/planet" } },
    glyphs: tileOrigin + "/fonts/{fontstack}/{range}.pbf",
    layers: [
      { id: "land", type: "background", paint: { "background-color": land } },
      {
        id: "green",
        type: "fill",
        source,
        "source-layer": "landcover",
        filter: ["in", "class", "wood", "grass", "farmland"],
        paint: { "fill-color": park, "fill-opacity": 0.65 },
      },
      {
        id: "parks",
        type: "fill",
        source,
        "source-layer": "park",
        paint: { "fill-color": park },
      },
      {
        id: "grounds",
        type: "fill",
        source,
        "source-layer": "landuse",
        filter: [
          "in",
          "class",
          "park",
          "cemetery",
          "recreation_ground",
          "pitch",
          "school",
          "university",
          "hospital",
        ],
        paint: {
          "fill-color": [
            "match",
            ["get", "class"],
            ["school", "university", "hospital"],
            dark ? "#30313d" : "#eae6ec",
            park,
          ],
        },
      },
      {
        id: "water",
        type: "fill",
        source,
        "source-layer": "water",
        paint: { "fill-color": water },
      },
      {
        id: "waterways",
        type: "line",
        source,
        "source-layer": "waterway",
        paint: {
          "line-color": water,
          "line-width": ["interpolate", ["linear"], ["zoom"], 9, 1, 16, 4],
        },
      },
      {
        id: "buildings",
        type: "fill",
        source,
        "source-layer": "building",
        minzoom: 13,
        paint: {
          "fill-opacity": ["interpolate", ["linear"], ["zoom"], 13, 0, 15, 1],
          "fill-color": dark ? "#343c47" : "#e6e3d9",
          "fill-outline-color": dark ? "#3a4350" : "#dbd8cd",
        },
      },
      {
        id: "paths",
        type: "line",
        source,
        "source-layer": "transportation",
        filter: ["in", "class", "path", "track", "rail", "transit"],
        minzoom: 12,
        paint: {
          "line-color": dark ? "#46515b" : "#c9c6bf",
          "line-dasharray": [3, 2],
          "line-width": 1.3,
        },
      },
      {
        id: "road-edges",
        type: "line",
        source,
        "source-layer": "transportation",
        filter: [
          "in",
          "class",
          "minor",
          "tertiary",
          "secondary",
          "primary",
          "trunk",
          "motorway",
        ],
        minzoom: 13,
        layout: { "line-cap": "round", "line-join": "round" },
        paint: {
          "line-color": edge,
          "line-width": [
            "interpolate",
            ["exponential", 1.6],
            ["zoom"],
            13,
            3,
            16,
            13,
            19,
            61,
          ],
        },
      },
      {
        id: "streets",
        type: "line",
        source,
        "source-layer": "transportation",
        filter: [
          "in",
          "class",
          "minor",
          "service",
          "tertiary",
          "secondary",
          "primary",
          "trunk",
          "motorway",
        ],
        layout: { "line-cap": "round", "line-join": "round" },
        paint: {
          "line-color": [
            "match",
            ["get", "class"],
            ["motorway", "trunk", "primary", "secondary"],
            major,
            road,
          ],
          "line-width": [
            "interpolate",
            ["exponential", 1.6],
            ["zoom"],
            5,
            0.6,
            13,
            ["match", ["get", "class"], "service", 0.8, "minor", 1.6, 2.8],
            16,
            ["match", ["get", "class"], "service", 4, "minor", 11, 15],
            19,
            ["match", ["get", "class"], "service", 21, "minor", 59, 78],
          ],
        },
      },
      {
        id: "borders",
        type: "line",
        source,
        "source-layer": "boundary",
        filter: ["<=", "admin_level", 4],
        paint: {
          "line-color": dark ? "#8692a1" : "#aaa4af",
          "line-width": 1,
          "line-dasharray": [5, 3],
        },
      },
      {
        id: "places",
        type: "symbol",
        source,
        "source-layer": "place",
        // CurbWatch supplies its own interactive city names.
        filter: [
          "all",
          [
            "in",
            "class",
            "state",
            "city",
            "town",
            "village",
            "suburb",
            "neighbourhood",
          ],
          [
            "!in",
            "name",
            "Bethesda",
            "Boulder",
            "Buffalo",
            "Colorado Springs",
            "Denver",
            "New York",
            "Syracuse",
            "Washington",
          ],
        ],
        layout: {
          "text-field": name,
          "text-font": font,
          "text-padding": 12,
          "text-size": ["match", ["get", "class"], "city", 16, "town", 14, 12],
        },
        paint: { ...halo, "text-color": text },
      },
      {
        id: "street-names",
        type: "symbol",
        source,
        "source-layer": "transportation_name",
        minzoom: 11,
        filter: ["has", "name"],
        layout: {
          "symbol-placement": "line",
          "symbol-spacing": 440,
          "text-field": name,
          "text-font": font,
          "text-offset": [0, -0.85],
          "text-size": ["interpolate", ["linear"], ["zoom"], 12, 11, 16, 13.5],
        },
        paint: { ...halo, "text-color": text },
      },
      {
        id: "landmarks",
        type: "symbol",
        source,
        "source-layer": "poi",
        minzoom: 14,
        filter: [
          "all",
          ["has", "name"],
          [
            "in",
            "class",
            "park",
            "hospital",
            "school",
            "college",
            "university",
            "museum",
            "library",
            "railway",
            "stadium",
            "parking",
          ],
        ],
        layout: {
          "text-field": name,
          "text-font": font,
          "text-size": 12,
          "text-padding": 12,
        },
        paint: { ...halo, "text-color": muted },
      },
    ],
  };
}
