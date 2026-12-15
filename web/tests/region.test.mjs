import { test } from "node:test";
import assert from "node:assert/strict";
import { NYC, places } from "../src/risk.ts";
import {
  activityUpdate,
  canvasRatio,
  cityAt,
  cityView,
  contains,
  constrain,
  gridZoom,
  latitude,
  mapPadding,
  north,
  overview,
  panOffset,
  sameWindow,
  scaleAt,
  splitView,
  streetZoom,
  viewBounds,
} from "../src/region.ts";

test("cached pans preserve the projection and repaint beyond the margin", () => {
  const center = places[NYC].point;
  for (const zoom of [10.25, 12.75, 16.25]) {
    const scale = scaleAt(zoom);
    for (const [x, y] of [
      [-82, 91],
      [75, -34],
      [0, 0],
    ]) {
      const moved = [
        center[0] - x / scale,
        latitude(north(center[1]) + y / scale),
      ];
      const offset = panOffset(center, moved, zoom);
      assert.ok(
        Math.abs(offset[0] - x) < 1e-6 && Math.abs(offset[1] - y) < 1e-6,
      );
    }
    assert.equal(
      panOffset(
        center,
        [center[0] + (mapPadding + 1) / scale, center[1]],
        zoom,
      ),
      undefined,
    );
  }
  assert.equal(canvasRatio(582, 1036, 3), 2);
  for (const [width, height] of [
    [4032, 2352],
    [8192, 4320],
    [10000, 320],
  ]) {
    const scale = canvasRatio(width, height, 2);
    assert.ok(
      width * height * scale ** 2 <= 5_000_001 && width * scale <= 8192,
    );
  }
});

test("pan strips cover every exposed corner without reloading the overlap", () => {
  const center = places[NYC].point;
  const win = { day: 1, start: 10, count: 2 };
  const view = (point, zoom = 12.25) =>
    viewBounds(point, zoom, 1280, 800, mapPadding);
  const previous = { bounds: view(center), window: win, extensions: 0 };
  const area = (b) => (b.east - b.west) * (b.north - b.south);
  for (const dx of [-0.022, 0, 0.022]) {
    for (const dy of [-0.017, 0, 0.017]) {
      const next = view([center[0] + dx, center[1] + dy]);
      const { areas, reuse } = activityUpdate(next, win, previous);
      assert.equal(reuse, previous);
      const old = previous.bounds;
      const intersection = {
        west: Math.max(next.west, old.west),
        east: Math.min(next.east, old.east),
        south: Math.max(next.south, old.south),
        north: Math.min(next.north, old.north),
      };
      assert.ok(areas.every((b) => contains(next, b) && area(b) > 0));
      assert.ok(
        Math.abs(
          areas.reduce((sum, b) => sum + area(b), area(intersection)) -
            area(next),
        ) < 1e-10,
      );
      for (const x of [next.west, next.east])
        for (const y of [next.south, next.north])
          assert.ok(
            [old, ...areas].some(
              (b) => x >= b.west && x <= b.east && y >= b.south && y <= b.north,
            ),
          );
    }
  }
  for (const [bounds, window, layer] of [
    [view(center, 10.25), win, previous],
    [view([-73.75, 40.7]), win, previous],
    [view(center), { ...win, start: 11 }, previous],
    [view(center), win, { ...previous, extensions: 3 }],
    [view(center), win, undefined],
  ])
    assert.deepEqual(activityUpdate(bounds, window, layer), {
      areas: [bounds],
      reuse: undefined,
    });
});

test("overview requests include off-center streets and stay within one city's bounds", () => {
  const screen = viewBounds([-74.3, 40.7], 12, 2519, 1380);
  assert.equal(cityAt([-74.3, 40.7]), undefined);
  const edge = cityView(NYC, screen);
  assert.ok(contains(screen, edge));
  assert.equal(edge.east, screen.east);
  assert.ok(edge.west > screen.west);
  for (const [code, { point }] of Object.entries(places)) {
    const city = cityView(code, viewBounds(point, gridZoom, 3840, 2160, 96));
    assert.ok(city.east - city.west <= 0.6 && city.north - city.south <= 0.6);
    const mobile = viewBounds(point, 13, 390, 844);
    const clipped = cityView(code, mobile);
    assert.ok(contains(city, clipped) && contains(mobile, clipped));
    assert.ok(clipped.west < point[0] && clipped.east > point[0]);
    assert.ok(clipped.south < point[1] && clipped.north > point[1]);
    if (code !== NYC) assert.equal(cityView(code, screen), undefined);
  }
});

test("overview activity is reusable only for the same local hours", () => {
  const win = { day: 1, start: 23, count: 2 };
  assert.ok(sameWindow(win, { ...win }));
  assert.ok(!sameWindow(win, undefined));
  for (const change of [{ day: 2 }, { start: 0 }, { count: 3 }])
    assert.ok(!sameWindow(win, { ...win, ...change }));
});

test("zooming all the way out fits the city buttons above the picker", () => {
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
