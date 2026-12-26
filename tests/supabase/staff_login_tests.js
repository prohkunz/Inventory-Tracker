// Staff logins against a real Supabase TEST project with the staff-login function deployed.
//   URL=https://<test>.supabase.co KEY=sb_publishable_... OWNER=email:password STORE=<store id> node tests/supabase/staff_login_tests.js
// Makes logins named t<random>... and closes them again.
const { createClient } = require(process.env.SUPABASE_JS || "@supabase/supabase-js");
const { URL: url, KEY: key, OWNER, STORE } = process.env, rnd = Math.random().toString(36).slice(2, 8), DOM = "@staff.inventory-pos.invalid";
if (/wsgjlxvvigyphdrgotop/.test(url)) throw new Error("That is the live project");
let pass = 0, fail = 0; const ok = (c, l, x) => { c ? pass++ : fail++; console.log((c ? "PASS: " : "FAIL: ") + l + (c ? "" : "  " + JSON.stringify(x))); };
const mk = () => createClient(url, key, { auth: { persistSession: false } });
const login = async (e, p) => { const c = mk(); const r = await c.auth.signInWithPassword({ email: e, password: p }); return r.error ? null : c; };
const call = async (c, body) => { const r = await c.functions.invoke("staff-login", { body: { store: STORE, ...body } }); return r.error ? { status: r.error.context.status, ...(await r.error.context.json()) } : { status: 200, ...r.data }; };
(async () => {
  const [oe, op] = OWNER.split(/:(.*)/), owner = await login(oe, op), pw = "start-" + rnd;
  const mkr = (u, role, c = owner) => call(c, { action: "create", name: "T " + role, username: u + rnd, password: pw, role });
  ok((await call(mk(), { action: "create" })).status === 401, "Nobody signed in: refused");
  const a = await mkr("tcash", "cashier"), m = await mkr("tman", "manager"); ok(a.status === 200 && m.status === 200, "Owner makes a cashier and a manager", [a, m]);
  const cash = await login("tcash" + rnd + DOM, pw), man = await login("tman" + rnd + DOM, pw); ok(cash && man, "They can sign in at once");
  ok((await cash.from("pos_products").select("id")).data.length > 0 && (await cash.from("products").select("id")).data.length === 0, "The cashier sees products without costs");
  ok(/taken/.test((await mkr("tcash", "cashier")).error), "A username can't be used twice");
  ok(/Usernames/.test((await call(owner, { action: "create", name: "x", username: "a b", password: pw, role: "cashier" })).error), "A bad username is refused");
  ok(/8 characters/.test((await call(owner, { action: "create", name: "x", username: "tx" + rnd, password: "short", role: "cashier" })).error), "A short password is refused");
  ok((await mkr("tow", "owner")).status === 400, "Nobody can be made a second owner");
  ok((await mkr("tz", "stock", cash)).status === 400 && (await call(cash, { action: "password", user: m.user_id, password: pw })).status === 400, "A cashier can do none of this");
  ok((await mkr("tz", "manager", man)).status === 400 && (await call(man, { action: "password", user: (await owner.auth.getUser()).data.user.id, password: pw })).status === 400, "A manager can't make managers or change the owner's password");
  const s = await mkr("tst", "stock", man); ok(s.status === 200, "A manager can add restocking staff", s);
  const other = createClient(url, key, { auth: { persistSession: false } }); await other.auth.signInWithPassword({ email: "tst" + rnd + DOM, password: pw });
  const own = await other.rpc("create_store", { p_name: "Other " + rnd });
  const cross = await other.functions.invoke("staff-login", { body: { store: own.data, action: "password", user: a.user_id, password: "stolen-pass" } });
  ok(cross.error && !(await login("tcash" + rnd + DOM, "stolen-pass")), "The owner of another store can't touch this login");
  const mem = (await owner.rpc("list_members", { p_store: STORE })).data, mail = mem.find((x) => x.role !== "owner" && !x.email.endsWith(DOM));
  if (mail) ok(/own email/.test((await call(owner, { action: "password", user: mail.user_id, password: pw })).error), "Someone with their own email keeps their password");
  ok((await call(owner, { action: "password", user: a.user_id, password: "second-" + rnd })).status === 200 && !(await login("tcash" + rnd + DOM, pw)) && await login("tcash" + rnd + DOM, "second-" + rnd), "A new password replaces the old one");
  ok((await cash.auth.refreshSession()).error, "Devices signed in with the old password are signed out");
  for (const x of [a, m, s]) await call(owner, { action: "remove", user: x.user_id });
  ok(!(await login("tcash" + rnd + DOM, "second-" + rnd)) && ((await man.from("pos_products").select("id")).data || []).length === 0, "A removed login is closed at once");
  const again = await mkr("tcash", "cashier"); ok(again.status === 200, "The username can be used again", again); await call(owner, { action: "remove", user: again.user_id });
  console.log(pass + " passed, " + fail + " failed"); process.exit(fail ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(2); });
