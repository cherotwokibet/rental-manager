import { test } from "node:test";
import assert from "node:assert/strict";
import { checkNewComplaint, ComplaintError, complaintRef, staffMove, tenantMove } from "../src/domain/complaints";

const ok = { category: "noise", title: "  Loud music  every night ", details: "From 11pm", photoPaths: [] };

test("a complaint is tidied and office-only when it is about bills or staff", () => {
  const c = checkNewComplaint(ok, "ag", "u1");
  assert.equal(c.title, "Loud music every night");
  assert.equal(c.officeOnly, false);
  assert.equal(checkNewComplaint({ ...ok, category: "staff" }, "ag", "u1").officeOnly, true);
  assert.equal(checkNewComplaint({ ...ok, category: "billing" }, "ag", "u1").officeOnly, true);
  assert.equal(checkNewComplaint({ ...ok, officeOnly: true }, "ag", "u1").officeOnly, true);
});

test("a complaint needs a known category, a title and the tenant's own photos", () => {
  assert.throws(() => checkNewComplaint({ ...ok, category: "x" }, "ag", "u1"), ComplaintError);
  assert.throws(() => checkNewComplaint({ ...ok, title: " a " }, "ag", "u1"), ComplaintError);
  assert.throws(() => checkNewComplaint({ ...ok, photoPaths: ["complaints/ag/u2/p.jpg"] }, "ag", "u1"), /Photo/);
  assert.throws(() => checkNewComplaint({ ...ok, photoPaths: ["repairs/ag/u1/p.jpg"] }, "ag", "u1"), /Photo/);
  assert.throws(() => checkNewComplaint({ ...ok, photoPaths: ["a", "b", "c", "d"] }, "ag", "u1"), /Up to/);
  assert.deepEqual(checkNewComplaint({ ...ok, photoPaths: ["complaints/ag/u1/p.jpg"] }, "ag", "u1").photoPaths, ["complaints/ag/u1/p.jpg"]);
});

test("the reference reads year, month and part of the id", () => {
  assert.equal(complaintRef("ab9xYZ", "2026-12-18T10:00:00Z"), "C-2612-AB9X");
});

test("office and caretaker moves", () => {
  assert.equal(staffMove("open", "in_review", "office"), "in_review");
  assert.equal(staffMove("open", "open", "office"), null);
  assert.equal(staffMove("in_review", "resolved", "caretaker"), "resolved");
  assert.throws(() => staffMove("open", "closed", "caretaker"), /Only the office/);
  assert.throws(() => staffMove("closed", "open", "caretaker"), /closed/);
  assert.equal(staffMove("closed", "open", "office"), "open");
  assert.throws(() => staffMove("open", "bogus", "office"), /Unknown/);
});

test("tenant moves: confirm only once sorted, reopen after, no replies once closed", () => {
  assert.equal(tenantMove("resolved", "confirm"), "closed");
  assert.throws(() => tenantMove("open", "confirm"), ComplaintError);
  assert.equal(tenantMove("resolved", "reopen"), "open");
  assert.throws(() => tenantMove("in_review", "reopen"), ComplaintError);
  assert.equal(tenantMove("in_review", "reply"), null);
  assert.throws(() => tenantMove("closed", "reply"), /closed/);
  assert.equal(tenantMove("open", "withdraw"), "closed");
});
