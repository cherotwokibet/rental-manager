// Commission terms per landlord, stored as a history under
//   agencies/{a}/landlords/{l}/commissionTerms/{effectiveFrom}
// with the latest terms mirrored on the landlord for display. Only Cloud
// Functions write them (rules block clients), and each change records who made it.
import { FieldValue, Firestore } from "firebase-admin/firestore";
import { CommissionTerms, termsForPeriod, validateTerms } from "./domain/commission";

export class InvalidTerms extends Error {}

/** Terms from before the history existed: the importer wrote commissionBps on the landlord. */
function legacyTerms(l: FirebaseFirestore.DocumentSnapshot): CommissionTerms | null {
  const bps = l.get("commissionBps");
  if (typeof bps !== "number") return null;
  return {
    rateBps: bps, basis: "rent_collected", flatMonthlyCents: 0, vatBps: 0, effectiveFrom: "0000-01",
    placeholder: l.get("commissionPlaceholder") === true,
  };
}

const pick = (d: FirebaseFirestore.DocumentData): CommissionTerms => ({
  rateBps: d.rateBps, basis: d.basis, flatMonthlyCents: d.flatMonthlyCents ?? 0, vatBps: d.vatBps ?? 0,
  effectiveFrom: d.effectiveFrom, placeholder: d.placeholder === true,
});

export async function commissionHistory(landlord: FirebaseFirestore.DocumentSnapshot): Promise<CommissionTerms[]> {
  const snap = await landlord.ref.collection("commissionTerms").get();
  if (!snap.empty) return snap.docs.map((d) => pick(d.data()));
  // No history yet: the importer's rate on the landlord applies to every month.
  const legacy = legacyTerms(landlord);
  return legacy ? [legacy] : [];
}

export async function commissionFor(landlord: FirebaseFirestore.DocumentSnapshot, period: string) {
  return termsForPeriod(await commissionHistory(landlord), period);
}

export async function setCommission(
  db: Firestore, agencyId: string, landlordId: string, input: Partial<CommissionTerms>, by: string,
): Promise<CommissionTerms> {
  const terms: CommissionTerms = {
    rateBps: Number(input.rateBps), basis: input.basis ?? "rent_collected",
    flatMonthlyCents: Number(input.flatMonthlyCents ?? 0), vatBps: Number(input.vatBps ?? 0),
    effectiveFrom: String(input.effectiveFrom), placeholder: input.placeholder === true,
  };
  const errs = validateTerms(terms);
  if (errs.length) throw new InvalidTerms(errs.join("; "));
  const lref = db.collection("agencies").doc(agencyId).collection("landlords").doc(landlordId);
  await db.runTransaction(async (tx) => {
    const l = await tx.get(lref);
    if (!l.exists) throw new InvalidTerms(`no landlord ${landlordId}`);
    const all = await tx.get(lref.collection("commissionTerms"));
    // First agreed terms: keep the importer's rate as history for the months before them.
    const legacy = all.empty ? legacyTerms(l) : null;
    if (legacy && legacy.effectiveFrom !== terms.effectiveFrom) {
      tx.set(lref.collection("commissionTerms").doc(legacy.effectiveFrom), { ...legacy, setBy: "import", setAt: FieldValue.serverTimestamp() });
    }
    const history = [...(legacy ? [legacy] : []), ...all.docs.map((d) => pick(d.data())).filter((h) => h.effectiveFrom !== terms.effectiveFrom), terms];
    const latest = history.reduce((a, b) => (b.effectiveFrom > a.effectiveFrom ? b : a));
    tx.set(lref.collection("commissionTerms").doc(terms.effectiveFrom), {
      ...terms, setBy: by, setAt: FieldValue.serverTimestamp(),
    });
    // Mirror the newest terms on the landlord so lists can show them without a query.
    tx.update(lref, {
      commission: latest, commissionBps: latest.rateBps, commissionPlaceholder: latest.placeholder,
    });
  });
  return terms;
}
