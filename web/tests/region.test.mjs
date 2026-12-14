import { test } from "node:test";
import assert from "node:assert/strict";
import { places } from "../src/risk.ts";
import {
  cityAt,
  contains,
  constrain,
  latitude,
  north,
  overview,
  scaleAt,
  splitView,
  streetZoom,
  viewBounds,
} from "../src/region.ts";

test("zooming all the way out fits the three city buttons above the picker", () => {
  for (const [width, height] of [
    [320, 568],
    [390, 844],
    [568, 320],
    [820, 1024],
    [1024, 768],
    [1280, 800],
    [1920, 1080],
    [2520, 1360],
  ]) {
    const fit = overview(width, height);
    const { center, zoom } = constrain([-79, 45], 0, fit);
    assert.deepEqual({ center, zoom }, fit);
    assert.ok(zoom < streetZoom);
    const scale = scaleAt(zoom);
    for (const {
      name,
      point: [lng, lat],
    } of Object.values(places)) {
      const x = width / 2 + (lng - center[0]) * scale;
      const y = height / 2 - (north(lat) - north(center[1])) * scale;
      const buttonHalfWidth = name === "Washington, DC" ? 83 : 77;
      const message = name + " at " + width + "×" + height;
      assert.ok(x >= buttonHalfWidth && x <= width - buttonHalfWidth, message);
      assert.ok(y > 60 && y < height - (height <= 470 ? 75 : 150), message);
      if (width < 730 && height < 830)
        assert.ok(x + buttonHalfWidth < width - 62, message);
    }
  }
});

test("street views cover every edge with bounded, rounded requests", () => {
  for (const { point } of Object.values(places)) {
    for (const [width, height] of [
      [390, 844],
      [2519, 1380],
      [3840, 2160],
    ]) {
      const visible = viewBounds(point, streetZoom, width, height);
      const padded = viewBounds(point, streetZoom, width, height, 96);
      assert.ok(contains(padded, visible));
      assert.ok(!contains(viewBounds(point, 16, width, height), visible));
      const parts = splitView(padded);
      for (const b of parts) {
        assert.ok(contains(padded, b));
        assert.ok(b.east > b.west && b.east - b.west <= 0.08);
        assert.ok(b.north > b.south && b.north - b.south <= 0.08);
        for (const value of Object.values(b))
          assert.equal(+value.toFixed(3), value);
      }
      const scale = scaleAt(streetZoom);
      for (const x of [-width / 2, 0, width / 2]) {
        for (const y of [-height / 2, 0, height / 2]) {
          const lng = point[0] + x / scale;
          const lat = latitude(north(point[1]) + y / scale);
          assert.ok(
            parts.some(
              (b) =>
                b.west <= lng &&
                lng <= b.east &&
                b.south <= lat &&
                lat <= b.north,
            ),
          );
        }
      }
    }
  }
});

test("street-level zoom and hit testing use the same coordinates in each city", () => {
  const fit = overview(390, 844);
  for (const [code, { point }] of Object.entries(places)) {
    assert.equal(cityAt(point), code);
    assert.deepEqual(constrain(point, 16, fit), { center: point, zoom: 16 });
    assert.ok(Math.abs(latitude(north(point[1])) - point[1]) < 1e-10);
  }
  assert.equal(cityAt(fit.center), undefined);
});
