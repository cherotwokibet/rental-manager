import { test } from "node:test";
import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import {
  caretakerSms, checkBreaches, earliestVacateDate, isMonthEnd, NoticeError, noticeParagraphs, NoticeView, regimeFor,
  remedyProblems, tenantSms, vacateProblems,
} from "../src/domain/tenancyNotice";
import { checkAgreement, tenancyClauses, AgreementError } from "../src/domain/agreement";
import { renderNoticePdf } from "../src/tenancyNotices";
import { renderAgreementPdf } from "../src/agreements";

test("which law: Rent Restriction at KES 2,500 or less, Cap 301 for short business leases, else Land Act", () => {
  assert.equal(regimeFor({ use: "residential" }, { rentCents: 2_500_00 }), "rent_restriction");
  assert.equal(regimeFor({ use: "residential" }, { rentCents: 2_501_00 }), "land_act");
  assert.equal(regimeFor({ use: "staff" }, { rentCents: 7_000_00 }), "land_act");
  assert.equal(regimeFor({ use: "commercial" }, { rentCents: 40_000_00, startDate: "2026-01-01" }), "business_premises");
  assert.equal(regimeFor({ use: "commercial" }, { rentCents: 40_000_00, startDate: "2026-01-01", endDate: "2031-01-01" }), "business_premises");
  assert.equal(regimeFor({ use: "commercial" }, { rentCents: 40_000_00, startDate: "2026-01-01", endDate: "2032-06-01" }), "land_act");
});

test("a notice to vacate ends on a month end at least one full month away", () => {
  assert.equal(earliestVacateDate("2026-12-18"), "2027-01-31");
  assert.equal(earliestVacateDate("2027-01-31"), "2027-02-28");
  assert.equal(earliestVacateDate("2026-11-01"), "2026-12-31");
  assert.ok(isMonthEnd("2028-02-29"));
  assert.ok(!isMonthEnd("2028-02-28"));
});

test("breaches other than unpaid rent need details", () => {
  assert.throws(() => checkBreaches([]), NoticeError);
  assert.throws(() => checkBreaches([{ type: "nuisance", details: "loud" }]), /Say what happened/);
  assert.throws(() => checkBreaches([{ type: "nope", details: "x" }]), /Unknown breach/);
  const b = checkBreaches([{ type: "rent_arrears" }, { type: "nuisance", clause: " 8 ", details: "Loud music after midnight on 3, 9 and 14 Dec." }]);
  assert.deepEqual(b[1], { type: "nuisance", clause: "8", details: "Loud music after midnight on 3, 9 and 14 Dec." });
});

test("a notice to remedy gives at least 30 days (Land Act s.75) and asks compensation for non-rent breaches", () => {
  const rent = [{ type: "rent_arrears" as const, details: "" }];
  assert.match(remedyProblems("land_act", { issuedOn: "2026-12-18", remedyBy: "2027-01-10", breaches: rent, arrearsCents: 100, compensationCents: null })[0], /at least 30 days.*2027-01-17/);
  assert.deepEqual(remedyProblems("land_act", { issuedOn: "2026-12-18", remedyBy: "2027-01-17", breaches: rent, arrearsCents: 100, compensationCents: null }), []);
  assert.match(remedyProblems("land_act", { issuedOn: "2026-12-18", remedyBy: "2027-01-17", breaches: rent, arrearsCents: 0, compensationCents: null })[0], /owes nothing/);
  const nuisance = [{ type: "nuisance" as const, details: "Loud music every night" }];
  assert.match(remedyProblems("land_act", { issuedOn: "2026-12-18", remedyBy: "2027-01-20", breaches: nuisance, arrearsCents: 0, compensationCents: null })[0], /compensation/);
  assert.deepEqual(remedyProblems("land_act", { issuedOn: "2026-12-18", remedyBy: "2027-01-20", breaches: nuisance, arrearsCents: 0, compensationCents: 0 }), []);
  // Controlled tenancies: the demand is allowed, no compensation rule.
  assert.deepEqual(remedyProblems("rent_restriction", { issuedOn: "2026-12-18", remedyBy: "2027-01-20", breaches: nuisance, arrearsCents: 0, compensationCents: null }), []);
});

test("a notice to vacate: Land Act only, after an open notice to remedy has run out, one full month, month end", () => {
  const remedy = { remedyBy: "2027-01-17", status: "open" };
  assert.match(vacateProblems("rent_restriction", { issuedOn: "2027-01-20", vacateBy: "2027-02-28", remedy })[0], /Rent Restriction Tribunal/);
  assert.match(vacateProblems("business_premises", { issuedOn: "2027-01-20", vacateBy: "2027-02-28", remedy })[0], /Form A/);
  assert.match(vacateProblems("land_act", { issuedOn: "2027-01-20", vacateBy: "2027-02-28", remedy: null })[0], /notice to remedy first/);
  assert.match(vacateProblems("land_act", { issuedOn: "2027-01-20", vacateBy: "2027-02-28", remedy: { ...remedy, status: "remedied" } })[0], /closed/);
  assert.match(vacateProblems("land_act", { issuedOn: "2027-01-10", vacateBy: "2027-02-28", remedy })[0], /Wait until/);
  assert.match(vacateProblems("land_act", { issuedOn: "2027-01-20", vacateBy: "2027-02-15", remedy })[0], /2027-02-28 or later/);
  assert.match(vacateProblems("land_act", { issuedOn: "2027-01-20", vacateBy: "2027-03-15", remedy })[0], /last day of a rent month/);
  assert.deepEqual(vacateProblems("land_act", { issuedOn: "2027-01-20", vacateBy: "2027-02-28", remedy }), []);
});

const view: NoticeView = {
  stage: "remedy", regime: "land_act", noticeId: "SC-205-L1-N1", issuedOn: "2026-12-18", agencyName: "Demo agency", agencyPhone: "0700 000 000",
  landlordName: "Baraka Holdings", tenantName: "Kiprono Sample", unitCode: "SC-205", buildingName: "Sunrise Court",
  breaches: [{ type: "rent_arrears", details: "" }, { type: "nuisance", clause: "8", details: "Loud music after midnight on 3, 9 and 14 December" }],
  arrearsCents: 22_200_00, compensationCents: 0, remedyBy: "2027-01-17", agreementDate: "2026-03-01",
};

test("the notice says what the law needs: breach, time to remedy, relief, no self-help", () => {
  const p = noticeParagraphs(view).join("\n");
  assert.match(p, /letting agents of your landlord, Baraka Holdings/);
  assert.match(p, /tenancy agreement dated 1 March 2026/);
  assert.match(p, /\(a\) Rent not paid: you owe KES 22,200\./);
  assert.match(p, /\(b\) Nuisance or disturbing neighbours \(clause 8 of your agreement\)\. Loud music/);
  assert.match(p, /pay the KES 22,200 you owe, and stop and put right the breach described above by 17 January 2027, which is 30 days/);
  assert.match(p, /relief against forfeiture under section 76/);
  assert.match(p, /Nobody will lock you out/);
  const rr = noticeParagraphs({ ...view, regime: "rent_restriction" }).join("\n");
  assert.match(rr, /Only the Tribunal can order you to leave/);
  const v = noticeParagraphs({ ...view, stage: "vacate", vacateBy: "2027-02-28", remedyNotice: { noticeId: "SC-205-L1-N1", issuedOn: "2026-12-18", remedyBy: "2027-01-17" } }).join("\n");
  assert.match(v, /leave the premises and hand back the keys on or before 28 February 2027/);
  assert.match(v, /apply to court for an order for possession/);
});

test("SMS to tenant and caretaker stay short and tell the caretaker what not to do", () => {
  const t = tenantSms(view, "Kiprono");
  assert.ok(t.length <= 320, `${t.length}`);
  assert.match(t, /put it right by 17 January 2027/);
  const c = caretakerSms(view);
  assert.ok(c.length <= 320, `${c.length}`);
  assert.match(c, /Do not lock the tenant out/);
});

test("notice and agreement PDFs render", async () => {
  const pdf = await renderNoticePdf(view);
  assert.ok(pdf.subarray(0, 4).toString() === "%PDF" && pdf.length > 1500);
  writeFileSync("/tmp/sample-notice-to-remedy.pdf", pdf);
  const terms = {
    agencyName: "Demo agency", landlordName: "Baraka Holdings", tenantName: "Kiprono Sample", unitCode: "SC-205", buildingName: "Sunrise Court",
    use: "residential", startDate: "2026-03-01", rentCents: 7_000_00, depositCents: 7_000_00, charges: [{ name: "Garbage", amountCents: 200_00 }],
    dueDay: 5, lateFee: "A late fee of 10% of unpaid rent is added if rent is still unpaid on 8 Jan.", paybill: "600100", regime: "land_act" as const,
  };
  const clauses = tenancyClauses(terms);
  assert.equal(clauses.length, 16);
  assert.match(clauses[1].text, /KES 7,000 a month.*paybill 600100.*5th.*garbage of KES 200/);
  assert.match(tenancyClauses({ ...terms, rentCents: 2_000_00, regime: "rent_restriction" })[11].text, /Rent Restriction Tribunal/);
  // Imported tenancies have no start date: leave a blank, never "from today".
  assert.match(tenancyClauses({ ...terms, startDate: null })[0].text, /from _+ \(the date the tenancy began\), month to month/);
  const a = await renderAgreementPdf(terms, clauses);
  assert.ok(a.subarray(0, 4).toString() === "%PDF");
  writeFileSync("/tmp/sample-tenancy-agreement.pdf", a);
});

test("agreements: each kind names its party; house rules are always shared with tenants", () => {
  assert.throws(() => checkAgreement({ kind: "tenancy" }), AgreementError);
  assert.equal(checkAgreement({ kind: "house_rules", propertyIds: ["P1"] }).sharedWithTenants, true);
  assert.equal(checkAgreement({ kind: "caretaker", memberUid: "u1" }).sharedWithTenants, false);
  assert.equal(checkAgreement({ kind: "management", landlordId: "L1", sharedWithTenants: true }).sharedWithTenants, true);
  assert.equal(checkAgreement({ kind: "tenancy", leaseId: "X", sharedWithTenants: true }).sharedWithTenants, false);
  assert.throws(() => checkAgreement({ kind: "management", landlordId: "L1", signedOn: "3/1/2026" }), /Signed on/);
});
