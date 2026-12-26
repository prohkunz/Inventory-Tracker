// Drives the real app against a Supabase TEST project (never the live one).
// Needs four users with password TP: owner@, cashier@, outsider@ (confirmed) and pending@example.com
// (not confirmed), no store owned by owner@ yet (delete the last run's store first), plus SB_URL, SB_KEY, SUPABASE_JS and playwright.
// Not covered: live updates between devices (websocket), confirmation emails, scanner, printer.
const { chromium } = require("playwright");
const { createClient } = require(process.env.SUPABASE_JS.replace(/dist\/umd.*/, ""));
const http = require("http"), fs = require("fs"), path = require("path"), crypto = require("crypto");
const { SB_URL, SB_KEY, TP } = process.env;
if (/wsgjlxvvigyphdrgotop/.test(SB_URL)) throw new Error("This is the live project. Tests must not run here.");
const APP = path.join(__dirname, "../.."), RUN = Date.now().toString(36), STORE = "Cloud Test " + RUN;
let pass = 0, fail = 0;
const ok = (c, label, extra) => { c ? pass++ : fail++; console.log((c ? "PASS: " : "FAIL: ") + label + (c || extra === undefined ? "" : "  [" + extra + "]")); };
async function api(email) {
  const c = createClient(SB_URL, SB_KEY, { auth: { persistSession: false } });
  if (email) { const r = await c.auth.signInWithPassword({ email, password: TP }); c.authError = r.error; c.uid = r.data.user && r.data.user.id; }
  return c;
}
(async () => {
  const files = http.createServer((q, s) => { const f = path.join(APP, q.url === "/" ? "index.html" : path.normalize(q.url.split("?")[0]));
    fs.readFile(f, (e, d) => { s.writeHead(e ? 404 : 200, { "content-type": f.endsWith(".html") ? "text/html" : "text/javascript" }); s.end(e ? "" : d); }); }).listen(0, "127.0.0.1");
  await new Promise((r) => files.once("listening", r));
  const BASE = "http://127.0.0.1:" + files.address().port;
  const px = process.env.HTTPS_PROXY && new URL(process.env.HTTPS_PROXY);
  const browser = await chromium.launch(px ? { proxy: { server: px.origin, username: px.username || undefined, password: px.password || undefined, bypass: "127.0.0.1" } } : {});
  const errors = [];
  async function open(email, pw = TP) {
    const ctx = await browser.newContext({ timezoneId: "Asia/Manila", serviceWorkers: "block", viewport: { width: 1280, height: 1000 } });
    const p = await ctx.newPage(); p.dialogs = [];
    p.on("pageerror", (e) => errors.push(e.message));
    p.on("dialog", (d) => { const a = p.dialogs.shift(); a === null ? d.dismiss() : d.accept(a); });
    await p.route(/cdn\.jsdelivr\.net/, (r) => r.fulfill({ path: process.env.SUPABASE_JS, contentType: "text/javascript" }));
    await p.route(/fonts\.g/, (r) => r.abort());
    await p.addInitScript(([url, key]) => { localStorage.setItem("inv.cfg.v1", JSON.stringify({ url, key }));
      if (!localStorage.getItem("inv.settings.v1")) localStorage.setItem("inv.settings.v1", '{"autoPrint":false}'); }, [SB_URL, SB_KEY]);
    await p.goto(BASE); await p.fill("#authEmail", email); await p.fill("#authPassword", pw); await p.click("#authBtn");
    return p;
  }
  const shut = async (p) => { await p.keyboard.press("Escape"); await p.waitForTimeout(150); };
  const until = async (f, ms = 15000) => { const t = Date.now(); let v; while (Date.now() - t < ms) { v = await f(); if (v) return v; await new Promise((r) => setTimeout(r, 300)); } return v; };

  // sign-in
  const bad = await open("owner@example.com", "wrong-password");
  ok(await until(async () => /invalid/i.test(await bad.textContent("#authMsg"))), "Wrong password is refused with a message"); await bad.context().close();
  const pend = await api("pending@example.com");
  ok(!!pend.authError, "An unconfirmed email cannot sign in", "signed in"); if (pend.authError) console.log("      (" + pend.authError.message + ")");

  // new owner sets up a store in the app
  const p = await open("owner@example.com");
  await p.waitForSelector("#storeScreen:not(.hidden)", { timeout: 20000 });
  await p.fill("#storeCreateBox input", STORE); await p.click("#storeCreateBox button");
  await p.waitForSelector("#appScreen:not(.hidden)", { timeout: 20000 });
  ok((await p.textContent("#storeName")) === STORE, "A new owner signs in and creates a store in the app");
  const owner = await api("owner@example.com");
  const st = (await owner.from("stores").select("id,plan").eq("name", STORE).single()).data;
  ok(!!(await owner.from("stores").update({ plan: "pro" }).eq("id", st.id)).error, "Owner cannot change their own plan through the web address");

  // more than 1,000 products
  const rows = [{ store_id: st.id, name: "Kape", sku: "KP1", quantity: 50, price: 65, cost_price: 45, created_at: "2026-01-01" }];
  for (let i = 1; i <= 1200; i++) rows.push({ store_id: st.id, name: "Item " + i, sku: "S" + i, quantity: 10, price: 10, cost_price: 7, created_at: "2026-02-01" });
  const ins = await owner.from("products").insert(rows); if (ins.error) throw ins.error;
  const kape = (await owner.from("products").select("id").eq("store_id", st.id).eq("name", "Kape").single()).data.id;
  const stock = async (id) => (await owner.from("products").select("quantity").eq("id", id).single()).data.quantity;
  const t0 = Date.now(); await p.reload(); await p.waitForSelector("#appScreen:not(.hidden)", { timeout: 20000 });
  await p.click('[data-view="pos"]'); await p.fill("#posSearch", "Kape");
  ok(await until(async () => await p.locator(`[data-pid="${kape}"]`).count() === 1), "All 1,201 products load from Supabase (" + ((Date.now() - t0) / 1000).toFixed(1) + " s after a reload)");

  // sale
  const sales = async () => (await owner.from("sales").select("*").eq("store_id", st.id).order("created_at")).data;
  await p.click(`[data-pid="${kape}"]`); await p.fill("#cashTendered", "100"); await p.click("#addPaymentBtn"); await p.click("#completeSaleBtn");
  await until(async () => (await sales()).length === 1); let s = (await sales())[0] || {};
  ok(+s.total === 65 && +s.tendered === 100 && +s.change_amt === 35 && await stock(kape) === 49, "Cash sale: total 65, change 35, stock down by one", JSON.stringify(s));
  await shut(p);
  // offline sale
  await p.waitForTimeout(500); await p.context().setOffline(true);
  await p.click(`[data-pid="${kape}"]`); await p.click("[data-quick]"); await p.click("#addPaymentBtn"); await p.click("#completeSaleBtn"); await p.waitForTimeout(1200); await shut(p);
  const during = (await sales()).length; await p.context().setOffline(false);
  await until(async () => (await sales()).length === 2, 30000); s = await sales();
  ok(during === 1 && s.length === 2 && await stock(kape) === 48, "A sale made offline is sent once the connection returns", during + "/" + s.length);

  // staff invitation
  const inv = await owner.rpc("invite_member", { p_store: st.id, p_email: "cashier@example.com", p_role: "cashier" });
  const c = await open("cashier@example.com");
  await until(async () => (await c.locator("#appScreen:not(.hidden)").count()) || (await c.locator(`.store-item:has-text("${STORE}")`).count()), 20000);
  if (await c.locator(`.store-item:has-text("${STORE}")`).isVisible()) await c.click(`.store-item:has-text("${STORE}")`);
  await c.waitForSelector("#appScreen:not(.hidden)", { timeout: 20000 });
  ok(!inv.error && (await c.textContent("#storeName")) === STORE && (await c.textContent("#storeRole")) === "cashier", "Invited staff sign in and land in the store as cashier");
  const cash = await api("cashier@example.com");
  await cash.from("products").update({ price: 1 }).eq("id", kape);
  ok(+(await owner.from("products").select("price").eq("id", kape).single()).data.price === 65, "Cashier cannot change a price through the web address");
  ok(!!(await cash.rpc("void_sale", { p_sale_id: s[0].id, p_reason: "x" })).error, "Cashier cannot void a sale");

  // outsiders
  const out = await api("outsider@example.com"), anon = await api();
  const seen = async (k) => { let n = 0; for (const t of ["stores", "store_members", "store_invites", "products", "sales", "sale_items", "payments", "history", "suppliers", "purchase_orders", "purchase_order_items", "cash_drawers", "cash_shifts", "cash_movements", "held_sales"]) n += ((await k.from(t).select("*").limit(5)).data || []).length; return n; };
  ok(await seen(out) === 0, "A signed-in stranger sees nothing in any table"); ok(await seen(anon) === 0, "Someone not signed in sees nothing in any table");
  const sell = (k, id, key, qty = 1, price = 10) => k.rpc("record_sale_v3", { p_store_id: st.id, p_items: [{ product_id: id, quantity: qty, unit_price: price, line_total: qty * price }], p_payments: [{ method: "cash", amount: qty * price }], p_discount: 0, p_discount_note: "", p_note: "", p_client_key: key, p_shift_id: null, p_sold_at: null, p_offline: false });
  ok(!!(await sell(out, kape, crypto.randomUUID(), 1, 65)).error, "A stranger cannot sell from the store");

  // many tills at once
  const one = (await owner.from("products").select("id").eq("store_id", st.id).eq("name", "Item 1").single()).data.id;
  const r1 = await Promise.all(Array.from({ length: 20 }, () => sell(cash, one, crypto.randomUUID())));
  ok(r1.filter((x) => !x.error).length === 10 && await stock(one) === 0, "20 sales at once of 10 pieces: 10 sold, 10 refused, stock 0", r1.filter((x) => !x.error).length + ", stock " + await stock(one));
  const two = (await owner.from("products").select("id").eq("store_id", st.id).eq("name", "Item 2").single()).data.id, key = crypto.randomUUID();
  const r2 = await Promise.all(Array.from({ length: 8 }, () => sell(cash, two, key)));
  ok(new Set(r2.map((x) => x.data)).size === 1 && await stock(two) === 9, "The same sale sent 8 times at once is recorded once", JSON.stringify(r2.map((x) => x.data || x.error.message)));
  ok(errors.length === 0, "No script errors on any screen", errors.slice(0, 3).join(" | "));
  await browser.close(); files.close();
  console.log(`${pass} passed, ${fail} failed`); process.exit(fail ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(2); });
