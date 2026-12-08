import { test } from "node:test";
import assert from "node:assert/strict";
import { phoneVariants } from "../src/tenantLogin";

test("phone variants cover how numbers are stored", () => {
  assert.deepEqual(phoneVariants("+254712345678"), ["254712345678", "0712345678", "+254712345678"]);
  assert.deepEqual(phoneVariants("+254110123456"), ["254110123456", "0110123456", "+254110123456"]);
  assert.deepEqual(phoneVariants("+14155550100"), []);
  assert.deepEqual(phoneVariants(""), []);
});
