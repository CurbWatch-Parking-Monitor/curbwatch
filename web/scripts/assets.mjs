import { copyFile, mkdir, readdir } from "node:fs/promises";
import sharp from "sharp";
const out = "generated/";
for (const path of ["ocr/core", "ocr/lang", "licenses"])
  await mkdir(out + path, { recursive: true });
for (const size of [180, 192, 512])
  await sharp(
    "../ios/CurbWatch/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
  )
    .resize(size, size)
    .png()
    .toFile(out + "icon-" + size + ".png");
await copyFile(
  "../ios/CurbWatch/Resources/syracuse-risk.json",
  out + "syracuse.json",
);
await copyFile(
  "node_modules/maplibre-gl/dist/maplibre-gl-worker.mjs",
  out + "map-worker.mjs",
);
await copyFile(
  "node_modules/tesseract.js/dist/worker.min.js",
  out + "ocr/worker.min.js",
);
await copyFile(
  "node_modules/@tesseract.js-data/eng/4.0.0_best_int/eng.traineddata.gz",
  out + "ocr/lang/eng.traineddata.gz",
);
for (const file of await readdir("node_modules/tesseract.js-core"))
  if (file.endsWith(".wasm.js"))
    await copyFile(
      "node_modules/tesseract.js-core/" + file,
      out + "ocr/core/" + file,
    );
for (const name of [
  "maplibre-gl",
  "@tesseract.js-data/eng",
  "tesseract.js",
  "tesseract.js-core",
  "idb",
]) {
  for (const file of await readdir("node_modules/" + name))
    if (/^(license|copying|notice)(\.|$)/i.test(file))
      await copyFile(
        "node_modules/" + name + "/" + file,
        out + "licenses/" + name.replace("/", "-") + "-" + file,
      );
}
