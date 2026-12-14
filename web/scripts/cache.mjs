import { readdir, readFile, writeFile } from "node:fs/promises";
import { join, relative, sep } from "node:path";
import { createHash } from "node:crypto";
const dir = "dist/browser/";
const files = (await readdir(dir, { recursive: true, withFileTypes: true }))
  .filter((f) => f.isFile())
  .map(
    (f) => "/" + relative(dir, join(f.parentPath, f.name)).split(sep).join("/"),
  )
  .filter(
    (f) =>
      !f.startsWith("/ocr/") && !f.startsWith("/licenses/") && f != "/sw.js",
  )
  .sort();
const worker = await readFile("scripts/worker.js", "utf8");
const hash = createHash("sha256").update(worker);
for (const f of files) hash.update(f).update(await readFile(dir + f));
await writeFile(
  dir + "sw.js",
  'const CACHE="cw-shell-' +
    hash.digest("hex").slice(0, 16) +
    '", FILES=' +
    JSON.stringify(files) +
    ";\n" +
    worker,
);
