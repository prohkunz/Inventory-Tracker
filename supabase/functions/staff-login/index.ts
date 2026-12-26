// Staff logins without email: the owner types a name, a username and a starting password.
// Creating a login needs the project's secret key, which must never reach a till, so it happens here.
//
// A username is stored as <username>@staff.inventory-pos.invalid. ".invalid" can never be a
// real domain, so no mail (such as a password reset) can ever reach a stranger.
//
// Deployed with verify_jwt off: the platform check only knows the old keys. The caller is checked below.
import { createClient } from "npm:@supabase/supabase-js@2.121.0";

const DOMAIN = "@staff.inventory-pos.invalid";
const MAX_MEMBERS = 50;
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const secret = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") || "{}").default || Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const admin = createClient(Deno.env.get("SUPABASE_URL")!, secret, { auth: { persistSession: false, autoRefreshToken: false } });

class Refusal extends Error {}
const refuse = (why: string): never => { throw new Refusal(why); };
const text = (v: unknown) => (typeof v === "string" ? v.trim() : "");
const isId = (v: string) => /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(v);

function password(v: unknown): string {
  if (typeof v !== "string" || v.length < 8) refuse("Use a password of at least 8 characters");
  if (new TextEncoder().encode(v as string).length > 72) refuse("That password is too long");
  return v as string;
}
async function roleOf(store: string, user: string): Promise<string | null> {
  const r = await admin.from("store_members").select("role").eq("store_id", store).eq("user_id", user).maybeSingle();
  if (r.error) throw r.error;
  return r.data?.role ?? null;
}
// the owner looks after everyone; a manager looks after cashiers and restocking staff
const mayManage = (mine: string | null, theirs: string | null) =>
  (mine === "owner" && ["manager", "cashier", "stock"].includes(theirs ?? "")) ||
  (mine === "manager" && ["cashier", "stock"].includes(theirs ?? ""));

// Only logins made here for this very store. Someone who joined with their own email keeps
// sole control of their password, even against the owner of a store they work in.
async function staffLogin(store: string, user: string) {
  const r = await admin.auth.admin.getUserById(user);
  if (r.error) throw r.error;
  if (r.data.user.app_metadata?.staff_of !== store) refuse("This person signs in with their own email");
}

async function create(store: string, mine: string | null, b: Record<string, unknown>) {
  const role = text(b.role), name = text(b.name), username = text(b.username).toLowerCase();
  if (!mayManage(mine, role)) refuse("You can't add someone with that role");
  if (!name || name.length > 40) refuse("Enter a name of up to 40 characters");
  if (!/^[a-z0-9]([._-]?[a-z0-9]){2,29}$/.test(username) || username.length > 30) {
    refuse("Usernames have 3 to 30 letters or numbers, without spaces");
  }
  const pw = password(b.password);
  const n = await admin.from("store_members").select("user_id", { count: "exact", head: true }).eq("store_id", store);
  if (n.error) throw n.error;
  if ((n.count ?? 0) >= MAX_MEMBERS) refuse("This store has reached its limit of " + MAX_MEMBERS + " people");

  const u = await admin.auth.admin.createUser({
    email: username + DOMAIN, password: pw, email_confirm: true, app_metadata: { staff_of: store },
  });
  if (u.error) {
    if (u.error.code === "email_exists") refuse("That username is taken. Try adding your shop's name, like " + username.slice(0, 20) + ".shop");
    if (u.error.code === "weak_password") refuse("That password is too easy to guess");
    throw u.error;
  }
  const m = await admin.from("store_members").insert({ store_id: store, user_id: u.data.user.id, role, display_name: name });
  if (m.error) {                                  // no half-made logins
    await admin.auth.admin.deleteUser(u.data.user.id);
    throw m.error;
  }
  return { user_id: u.data.user.id, username };
}

async function resetPassword(store: string, mine: string | null, user: string, b: Record<string, unknown>) {
  if (!mayManage(mine, await roleOf(store, user))) refuse("Not allowed");
  await staffLogin(store, user);
  const r = await admin.auth.admin.updateUserById(user, { password: password(b.password) });
  if (r.error?.code === "weak_password") refuse("That password is too easy to guess");
  if (r.error) throw r.error;
  return { ok: true };
}

// The login is closed, not deleted, so past sales still show whose they were. The username becomes free.
async function remove(store: string, mine: string | null, user: string) {
  if (!mayManage(mine, await roleOf(store, user))) refuse("Not allowed");
  await staffLogin(store, user);
  const u = await admin.auth.admin.updateUserById(user, {
    email: "removed-" + user + DOMAIN, email_confirm: true,
    password: crypto.randomUUID() + crypto.randomUUID().slice(0, 30), ban_duration: "876000h",
  });
  if (u.error) throw u.error;
  const d = await admin.from("store_members").delete().eq("store_id", store).eq("user_id", user);
  if (d.error) throw d.error;
  return { ok: true };
}

const reply = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return reply(405, { error: "Not allowed" });
  try {
    const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    const who = token ? await admin.auth.getUser(token) : null;
    if (!who || who.error || !who.data.user) return reply(401, { error: "Please sign in again" });

    const b = await req.json().catch(() => null);
    if (!b || typeof b !== "object") refuse("Invalid request");
    const store = text(b.store), user = text(b.user);
    if (!isId(store) || (b.action !== "create" && !isId(user))) refuse("Invalid request");
    const mine = await roleOf(store, who.data.user.id);
    if (mine !== "owner" && mine !== "manager") refuse("Only the owner or a manager can do this");

    if (b.action === "create") return reply(200, await create(store, mine, b));
    if (b.action === "password") return reply(200, await resetPassword(store, mine, user, b));
    if (b.action === "remove") return reply(200, await remove(store, mine, user));
    return refuse("Invalid request");
  } catch (e) {
    if (e instanceof Refusal) return reply(400, { error: e.message });
    console.error("staff-login", (e as { code?: string })?.code, (e as Error)?.message);   // never the request: it holds a password
    return reply(500, { error: "Something went wrong. Please try again" });
  }
});
