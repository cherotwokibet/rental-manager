import { test } from "node:test";
import assert from "node:assert/strict";
import { checkManualPayment, checkProof, codeInMessage } from "../src/domain/manualPayment";

const today = "2026-12-23";
const ok = { unitId: "A-1", amountKes: 1500.5, method: "bank" as const, reference: " FT123 ", paidOn: "2026-12-20" };

test("a bank payment keeps its reference", () => {
  const p = checkManualPayment(ok, today);
  assert.equal(p.amountCents, 150_050);
  assert.equal(p.reference, "FT123");
});

test("what the office must fix before it is saved", () => {
  const bad = (over: object, msg: RegExp) => assert.throws(() => checkManualPayment({ ...ok, ...over }, today), msg);
  bad({ amountKes: 0 }, /amount/);
  bad({ amountKes: Number.NaN }, /amount/);
  bad({ amountKes: 20_000_000 }, /too large/);
  bad({ reference: "" }, /bank reference/);
  bad({ paidOn: "2026-12-24" }, /future/);
  bad({ paidOn: "2024-12-24" }, /over a year/);
  bad({ paidOn: "yesterday" }, /day it was paid/);
  bad({ method: "mpesa", reference: "ABC" }, /M-Pesa code/);
  bad({ method: "cheque" }, /How was it paid/);
});

test("cash needs no reference; an M-Pesa code is tidied", () => {
  assert.equal(checkManualPayment({ ...ok, method: "cash", reference: null }, today).reference, null);
  assert.equal(checkManualPayment({ ...ok, method: "mpesa", reference: "tla0000001" }, today).reference, "TLA0000001");
});

test("proof: the message must carry the code typed, and files must be the user's own uploads", () => {
  const mine = "paymentProofs/ag/me/";
  const msg = "TLA1B2C3D4 Confirmed. You have received Ksh12,000.00 from JANE DEMO 0712345678 on 3/12/26 at 4:05 PM New M-PESA balance is Ksh90,000.00.";
  assert.equal(codeInMessage(msg), "TLA1B2C3D4");
  assert.equal(codeInMessage("sent from 0712345678 by EVERYTHING"), null);
  assert.deepEqual(checkProof({ method: "mpesa", mpesaMessage: ` ${msg} ` }, "TLA1B2C3D4", mine), { message: msg, files: [] });
  assert.throws(() => checkProof({ method: "mpesa", mpesaMessage: msg }, "TLA1B2C3D5", mine), /not the one in the M-Pesa message/);
  assert.equal(checkProof({ method: "bank", mpesaMessage: msg }, "FT1", mine), null, "a message left from another choice is dropped");
  const file = { path: `${mine}slip.pdf`, name: "slip.pdf" };
  assert.deepEqual(checkProof({ method: "bank", proofFiles: [file] }, "FT1", mine), { message: null, files: [file] });
  for (const path of ["paymentProofs/ag/other/slip.pdf", `${mine}../x/slip.pdf`, "agreements/ag/x.pdf"]) {
    assert.throws(() => checkProof({ method: "bank", proofFiles: [{ path, name: "x" }] }, "FT1", mine), /cannot be attached/);
  }
  assert.throws(() => checkProof({ method: "cash", proofFiles: [file, file, file, file] }, null, mine), /up to 3/);
});
