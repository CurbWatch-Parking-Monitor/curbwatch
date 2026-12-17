import {
  copyFile,
  mkdir,
  readdir,
  readFile,
  writeFile,
} from "node:fs/promises";
import sharp from "sharp";
const out = "generated/";
for (const path of ["ocr/core", "ocr/lang", "licenses", "fonts"])
  await mkdir(out + path, { recursive: true });
// Serve the same 404 in development, the standalone build and the installed app.
for (const file of [
  "404.html",
  "style.css",
  "theme.js",
  "logo.svg",
  "fonts/inter.woff2",
])
  await copyFile("../landing/" + file, out + file);
// Animate the existing logo's outlines independently. The last subpath of
// w-and-mustang is the W. The preceding ones are the car and its cutouts.
const logo = await readFile(out + "logo.svg", "utf8");
const [ring, combined] = [...logo.matchAll(/<path d="([^"]+)"/g)].map(
  (match) => match[1],
);
const split = combined.lastIndexOf("M");
if (split <= 0) throw new Error("Expected separate car and W outlines");
await writeFile(
  out + "splash.svg",
  `<svg xmlns="http://www.w3.org/2000/svg">
    <path id="ring" d="${ring}"/>
    <path id="car" fill-rule="evenodd" d="${combined.slice(0, split)}"/>
    <path id="w" d="${combined.slice(split)}"/>
  </svg>`,
);
await copyFile("../landing/fonts/Inter.txt", out + "licenses/Inter.txt");
for (const size of [180, 192, 512])
  await sharp(
    "../ios/CurbWatch/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
  )
    .resize(size, size)
    .png()
    .toFile(out + "icon-" + size + ".png");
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
