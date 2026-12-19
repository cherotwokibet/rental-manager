/**
 * Users: the agency admin adds office staff and caretakers, changes their role
 * or buildings, resends the invite, and disables or removes their access.
 *
 * - An account is made at once (Firebase Auth), with the claims the rules read:
 *   { agencyId, role, propertyIds? }. Email accounts have no password: the
 *   person sets one from the sign-in page ("First time? Set your password").
 *   Phone accounts sign in with an SMS code, like tenants.
 * - The invite is sent through the agency's email and SMS senders (mock in the
 *   demo) and also returned, so the admin can copy it or send it by WhatsApp.
 * - Each person has a record at agencies/{a}/members/{uid} (functions write it).
 * - Role, building, disable and remove changes sign the person out everywhere,
 *   so the new access applies when they next sign in. (A token already issued
 *   keeps working until it expires, at most an hour.)
 */
import type { Firestore } from "firebase-admin/firestore";
import { FieldValue } from "firebase-admin/firestore";
import type { Auth, UserRecord } from "firebase-admin/auth";
import type { SmsProvider } from "./reminders";
import type { EmailProvider } from "./email";
import {
  ALL_BUILDINGS, buildings, checkChange, inviteText, memberInput, memberStatus, OFFICE_NEEDS_EMAIL, OFFICE_ROLES, ROLE_LABEL, siteFor, Sites, TEAM_ROLES, TeamError, TeamRole,
} from "./domain/team";

export interface Senders { email: EmailProvider; sms: SmsProvider | null }

interface Claims { agencyId?: string; role?: string; propertyIds?: string[]; owner?: boolean; passOwner?: boolean; demoPass?: string }

const isTeam = (c: Claims | undefined, agencyId: string) =>
  !!c && c.agencyId === agencyId && TEAM_ROLES.includes(c.role as TeamRole) && !c.demoPass;

async function properties(db: Firestore, agencyId: string) {
  const snap = await db.collection(`agencies/${agencyId}/properties`).get();
  return new Map(snap.docs.map((d) => [d.id, String(d.get("name") ?? d.id)]));
}

async function agencyName(db: Firestore, agencyId: string) {
  return String((await db.doc(`agencies/${agencyId}`).get()).get("name") ?? "your agency");
}

async function userBy(auth: Auth, by: { email?: string | null; phone?: string | null }): Promise<UserRecord | null> {
  const get = async (f: () => Promise<UserRecord>) => f().catch((e) => {
    if ((e as { code?: string }).code === "auth/user-not-found") return null;
    throw e;
  });
  return (by.email ? await get(() => auth.getUserByEmail(by.email!)) : null)
    ?? (by.phone ? await get(() => auth.getUserByPhoneNumber(by.phone!)) : null);
}

/**
 * When they last signed in, or null if they never have. lastRefreshTime is set by
 * the first sign-in and stays null until then. lastSignInTime alone is not enough:
 * the Auth emulator fills it in at creation, and both times are whole seconds, so a
 * sign-in in the same second as the invite looks like none.
 */
export function signedInAt(m: { lastSignInTime?: string | null; lastRefreshTime?: string | null; creationTime: string }): string | null {
  const signIn = m.lastSignInTime ? new Date(m.lastSignInTime) : null;
  if (m.lastRefreshTime) return (signIn ?? new Date(m.lastRefreshTime)).toISOString();
  // Older accounts may have no refresh time: count a sign-in clearly after creation.
  return signIn && signIn.getTime() - new Date(m.creationTime).getTime() > 2000 ? signIn.toISOString() : null;
}

/** Everyone with office or caretaker access to the agency, newest first. */
export async function listTeam(db: Firestore, auth: Auth, agencyId: string) {
  const users: UserRecord[] = [];
  let page: string | undefined;
  do {
    const r = await auth.listUsers(1000, page);
    users.push(...r.users.filter((u) => isTeam(u.customClaims as Claims, agencyId) && !u.uid.startsWith("pass-")));
    page = r.pageToken;
  } while (page);
  const records = new Map((await db.collection(`agencies/${agencyId}/members`).get()).docs.map((d) => [d.id, d.data()]));
  const props = await properties(db, agencyId);
  return users.map((u) => {
    const c = u.customClaims as Claims;
    const m = records.get(u.uid) ?? {};
    const lastSignIn = signedInAt(u.metadata);
    return {
      uid: u.uid,
      name: String(m.name ?? u.displayName ?? u.email ?? u.phoneNumber ?? "Unnamed"),
      email: u.email ?? null,
      phone: u.phoneNumber ?? null,
      role: c.role as TeamRole,
      propertyIds: c.propertyIds ?? [],
      buildings: (c.propertyIds ?? []).map((id) => id === ALL_BUILDINGS ? "All buildings" : props.get(id) ?? id),
      owner: c.owner === true,
      status: memberStatus({ disabled: u.disabled, lastSignIn }),
      lastSignIn,
      createdAt: new Date(u.metadata.creationTime).toISOString(),
      invitedBy: (m.invitedByName as string | undefined) ?? null,
      invitesSent: (m.invitesSent as number | undefined) ?? 0,
      lastInviteAt: (m.lastInviteAt as string | undefined) ?? null,
    };
  }).sort((a, b) => Number(b.owner) - Number(a.owner) || b.createdAt.localeCompare(a.createdAt));
}

/** Sends the invite by email and/or SMS; a sender that fails is noted, not fatal (the admin can copy the invite). */
async function deliver(db: Firestore, senders: Senders, agencyId: string, uid: string, m: { email: string | null; phone: string | null }, text: string, now: Date) {
  const sent: { via: "email" | "sms"; to: string; ok: boolean; id?: string; error?: string }[] = [];
  if (m.email) {
    try {
      const r = await senders.email.send({ to: m.email, subject: "You have been added to the rental manager", text });
      sent.push({ via: "email", to: m.email, ok: true, id: r.id });
    } catch (e) { sent.push({ via: "email", to: m.email, ok: false, error: String((e as Error).message ?? e) }); }
  }
  if (m.phone) {
    if (!senders.sms) sent.push({ via: "sms", to: m.phone, ok: false, error: "No SMS sender set up yet" });
    else {
      try {
        const r = await senders.sms.send(m.phone, text);
        sent.push({ via: "sms", to: m.phone, ok: true, id: r.id });
      } catch (e) { sent.push({ via: "sms", to: m.phone, ok: false, error: String((e as Error).message ?? e) }); }
    }
  }
  await db.doc(`agencies/${agencyId}/members/${uid}`).set({
    invitesSent: FieldValue.increment(1), lastInviteAt: now.toISOString(),
    inviteLog: FieldValue.arrayUnion({ at: now.toISOString(), sent, provider: { email: senders.email.name, sms: senders.sms?.name ?? "none" } }),
  }, { merge: true });
  return sent;
}

async function actorName(auth: Auth, uid: string) {
  const u = await auth.getUser(uid).catch(() => null);
  return u?.displayName || u?.email || u?.phoneNumber || "an admin";
}

export async function inviteMember(
  db: Firestore, auth: Auth, senders: Senders, actorUid: string, agencyId: string,
  input: Record<string, unknown>, sites: Sites, now = new Date(),
) {
  const props = await properties(db, agencyId);
  const m = memberInput(input, [...props.keys()]);
  // One account per email or number: an existing one is reused only if it has no access anywhere yet.
  let user = await userBy(auth, m);
  if (user) {
    const c = user.customClaims as Claims | undefined;
    if (c?.role) {
      const here = c.agencyId === agencyId;
      throw new TeamError("already-exists", here
        ? `${m.email ?? m.phone} already has access here${c.role === "tenant" ? " as a tenant" : ""}. Find them in the list to change it.`
        : `${m.email ?? m.phone} already has an account with another agency. Use a different email or number.`);
    }
    const other = m.email && m.phone ? await userBy(auth, { phone: m.phone }) : null;
    if (other && other.uid !== user.uid) throw new TeamError("already-exists", `${m.phone} is already used by another account.`);
    user = await auth.updateUser(user.uid, { displayName: m.name, ...(m.email && !user.email ? { email: m.email } : {}), ...(m.phone && !user.phoneNumber ? { phoneNumber: m.phone } : {}) });
  } else {
    if (m.email && m.phone && await userBy(auth, { phone: m.phone })) throw new TeamError("already-exists", `${m.phone} is already used by another account.`);
    user = await auth.createUser({ displayName: m.name, ...(m.email ? { email: m.email, emailVerified: false } : {}), ...(m.phone ? { phoneNumber: m.phone } : {}) });
  }
  await auth.setCustomUserClaims(user.uid, { agencyId, role: m.role, ...(m.role === "caretaker" ? { propertyIds: m.propertyIds } : {}) });
  const invitedByName = await actorName(auth, actorUid);
  await db.doc(`agencies/${agencyId}/members/${user.uid}`).set({
    name: m.name, email: m.email, phone: m.phone, role: m.role, propertyIds: m.propertyIds,
    invitedBy: actorUid, invitedByName, invitedAt: now.toISOString(), removedAt: FieldValue.delete(), removedBy: FieldValue.delete(),
    history: FieldValue.arrayUnion({ at: now.toISOString(), by: actorUid, what: `added as ${ROLE_LABEL[m.role]}` }),
  }, { merge: true });
  const invite = inviteText({ ...m, agencyName: await agencyName(db, agencyId), appUrl: siteFor(m.role, sites), buildings: m.propertyIds.map((id) => props.get(id) ?? id) });
  const sent = await deliver(db, senders, agencyId, user.uid, m, invite, now);
  return { uid: user.uid, invite, sent };
}

async function target(auth: Auth, agencyId: string, uid: unknown) {
  if (typeof uid !== "string" || !uid || uid.startsWith("pass-")) throw new TeamError("not-found", "No such user");
  const u = await auth.getUser(uid).catch(() => null);
  if (!u || !isTeam(u.customClaims as Claims, agencyId)) throw new TeamError("not-found", "No such user in this agency");
  return u;
}

/** Name, role and (for caretakers) buildings. A new role or buildings signs them out so it applies at once. */
export async function updateMember(db: Firestore, auth: Auth, actorUid: string, agencyId: string, input: Record<string, unknown>, now = new Date()) {
  const u = await target(auth, agencyId, input.uid);
  const c = u.customClaims as Claims;
  const role = (input.role ?? c.role) as TeamRole;
  if (!TEAM_ROLES.includes(role)) throw new TeamError("invalid-argument", "Choose a role: office admin, office accounts or caretaker.");
  const props = await properties(db, agencyId);
  const propertyIds = role === "caretaker" ? buildings(input.propertyIds ?? c.propertyIds, [...props.keys()]) : [];
  const roleChanged = role !== c.role;
  if (roleChanged && OFFICE_ROLES.includes(role) && !u.email) throw new TeamError("invalid-argument", OFFICE_NEEDS_EMAIL);
  const buildingsChanged = propertyIds.join() !== (c.propertyIds ?? []).slice().sort().join();
  checkChange({ uid: actorUid }, { uid: u.uid, owner: c.owner }, roleChanged || buildingsChanged ? "role" : "edit");
  const name = input.name == null ? null : String(input.name).trim().replace(/\s+/g, " ");
  if (name != null && (name.length < 2 || name.length > 80)) throw new TeamError("invalid-argument", "Their name, please (2 to 80 letters).");
  if (name) await auth.updateUser(u.uid, { displayName: name });
  if (roleChanged || buildingsChanged) {
    const { propertyIds: _old, ...rest } = c;
    await auth.setCustomUserClaims(u.uid, { ...rest, role, ...(role === "caretaker" ? { propertyIds } : {}) });
    await auth.revokeRefreshTokens(u.uid);
  }
  const what = [roleChanged && `role ${ROLE_LABEL[c.role as TeamRole]} to ${ROLE_LABEL[role]}`, !roleChanged && buildingsChanged && "buildings changed", name && name !== u.displayName && "name changed"].filter(Boolean).join(", ");
  await db.doc(`agencies/${agencyId}/members/${u.uid}`).set({
    ...(name ? { name } : {}), role, propertyIds,
    ...(what ? { history: FieldValue.arrayUnion({ at: now.toISOString(), by: actorUid, what }) } : {}),
  }, { merge: true });
  return { signedOut: roleChanged || buildingsChanged };
}

/** disable, enable, remove, or resend the invite. */
export async function changeAccess(
  db: Firestore, auth: Auth, senders: Senders, actorUid: string, agencyId: string,
  input: { uid?: unknown; action?: unknown }, sites: Sites, now = new Date(),
) {
  const u = await target(auth, agencyId, input.uid);
  const c = u.customClaims as Claims;
  const ref = db.doc(`agencies/${agencyId}/members/${u.uid}`);
  const log = (what: string) => ref.set({ history: FieldValue.arrayUnion({ at: now.toISOString(), by: actorUid, what }) }, { merge: true });
  switch (input.action) {
    case "disable":
      checkChange({ uid: actorUid }, { uid: u.uid, owner: c.owner }, "disable");
      await auth.updateUser(u.uid, { disabled: true });
      await auth.revokeRefreshTokens(u.uid);
      await log("access turned off");
      return { status: "disabled" };
    case "enable":
      checkChange({ uid: actorUid }, { uid: u.uid, owner: c.owner }, "disable");
      await auth.updateUser(u.uid, { disabled: false });
      await log("access turned back on");
      return { status: memberStatus({ disabled: false, lastSignIn: u.metadata.lastSignInTime ?? null }) };
    case "remove":
      checkChange({ uid: actorUid }, { uid: u.uid, owner: c.owner }, "remove");
      await auth.revokeRefreshTokens(u.uid);
      await auth.deleteUser(u.uid);
      // The record stays (who was added, by whom, when removed); the account is gone.
      await ref.set({ removedAt: now.toISOString(), removedBy: actorUid, history: FieldValue.arrayUnion({ at: now.toISOString(), by: actorUid, what: "removed" }) }, { merge: true });
      return { status: "removed" };
    case "resend": {
      checkChange({ uid: actorUid }, { uid: u.uid, owner: c.owner }, "resend");
      if (u.disabled) throw new TeamError("failed-precondition", "Their access is turned off. Turn it back on first.");
      const props = await properties(db, agencyId);
      const m = { email: u.email ?? null, phone: u.phoneNumber ?? null };
      const name = String((await ref.get()).get("name") ?? u.displayName ?? "");
      const invite = inviteText({ name, ...m, role: c.role as TeamRole, agencyName: await agencyName(db, agencyId), appUrl: siteFor(c.role as TeamRole, sites), buildings: (c.propertyIds ?? []).map((id) => props.get(id) ?? id) });
      const sent = await deliver(db, senders, agencyId, u.uid, m, invite, now);
      return { status: "resent", invite, sent };
    }
    default:
      throw new TeamError("invalid-argument", "action must be disable, enable, remove or resend");
  }
}
