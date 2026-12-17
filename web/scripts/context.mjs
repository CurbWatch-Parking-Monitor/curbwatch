// Offline context layer, © OpenStreetMap contributors, ODbL 1.0.
// Source https://api.openstreetmap.org/api/0.6/map.json?bbox=-76.152,43.032,-76.122,43.051
// node scripts/context.mjs /path/to/map.json
import { readFileSync, writeFileSync } from "node:fs";
const { elements } = JSON.parse(readFileSync(process.argv[2]));
const nodes = new Map(
  elements
    .filter((e) => e.type === "node")
    .map((n) => [n.id, [+n.lon.toFixed(5), +n.lat.toFixed(5)]]),
);
const layer = [];
for (const { type, nodes: ids, tags: t } of elements) {
  if (type !== "way" || !t || !ids || !ids.every((id) => nodes.has(id)))
    continue;
  const closed = ids[0] === ids.at(-1);
  const kind = t.highway
    ? ["footway", "steps", "path", "cycleway"].includes(t.highway)
      ? "trail"
      : "road"
    : !closed
      ? ""
      : t.building
        ? "building"
        : t.natural === "water"
          ? "water"
          : t.leisure ||
              ["grass", "forest", "recreation_ground"].includes(t.landuse) ||
              t.natural === "wood"
            ? "park"
            : t.amenity === "parking"
              ? "lot"
              : "";
  if (kind)
    layer.push([
      kind,
      ids.flatMap((id) => nodes.get(id)),
      ["park", "water"].includes(kind) || t.amenity === "university"
        ? t.name || ""
        : "",
    ]);
}
writeFileSync("../backend/map_context/syracuse-context.json", JSON.stringify(layer));
