import Ajv from "ajv/dist/2020.js";
import addFormats from "ajv-formats";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const schema = JSON.parse(
  readFileSync(
    new URL("../../docs/analytics/events-v1.schema.json", import.meta.url),
  ),
);
const validator = addFormats(new Ajv({ strict: false })).compile(schema);
export function validateBatch(batch) {
  assert.ok(validator(batch), JSON.stringify(validator.errors?.slice(-3)));
  assert.ok(JSON.stringify(batch).length <= 32768);
  for (const event of batch.events) {
    assert.ok(["web", "pwa"].includes(event.surface));
    assert.ok(JSON.stringify(event).length <= 2048);
  }
}
