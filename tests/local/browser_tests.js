// Drives the real app in a browser and checks the database afterwards.
const { chromium } = require("playwright");
const { execFileSync } = require("child_process");
const sql = (q) => execFileSync("psql", ["-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-d", process.env.DB, "-c", q]).toString().trim();
const BASE = "http://127.0.0.1:" + process.env.PORT;
const KAPE = "10000000-0000-0000-0000-000000000001";
const HELD = /rest\/v1\/held_sales/;               // only DELETE requests are slowed or cut below
let pass = 0, fail = 0;
const ok = (c, label, extra) => { c ? pass++ : fail++; console.log((c ? "PASS: " : "FAIL: ") + label + (c || extra === undefined ? "" : "  [" + extra + "]")); };

(async () => {
  const browser = await chromium.launch();
  const errors = [];
  async function login(email, store) {
    const ctx = await browser.newContext({ timezoneId: "Asia/Manila", serviceWorkers: "block", viewport: { width: 1280, height: 1000 } });
    const page = await ctx.newPage();
    page.on("pageerror", (e) => errors.push(e.message));
    page.dialogs = [];                       // answers for prompt/confirm, in order; default: accept
    page.on("dialog", (d) => { const a = page.dialogs.shift(); page.lastDialog = d.message(); a === null ? d.dismiss() : d.accept(a); });
    await page.route(/cdn\.jsdelivr\.net/, (r) => r.fulfill({ path: process.env.SUPABASE_JS, contentType: "text/javascript" }));
    await page.route(/fonts\.g/, (r) => r.abort());
    await page.addInitScript((u) => {
      localStorage.setItem("inv.cfg.v1", JSON.stringify({ url: u, key: "anon" }));
      if (!localStorage.getItem("inv.settings.v1")) localStorage.setItem("inv.settings.v1", '{"autoPrint":false}');
    }, BASE);
    await page.goto(BASE);
    await page.fill("#authEmail", email); await page.fill("#authPassword", "x"); await page.click("#authBtn");
    if (store) await page.click(`.store-item:has-text("${store}")`);
    await page.waitForSelector("#appScreen:not(.hidden)");
    await page.waitForSelector("#productGrid [data-pid], .pos-grid [data-pid], [data-pid]", { timeout: 15000 }).catch(() => {});
    return page;
  }
  const idle = (p, ms = 500) => p.waitForTimeout(ms);
  const closeAll = async (p) => { await p.keyboard.press("Escape"); await idle(p, 100); };
  // on the selling screen most buttons are inside the menu
  const menu = async (p, id) => { if (await p.locator("#menuBtn").isVisible()) await p.click("#menuBtn"); await p.click(id); };
  const add = (p, id = KAPE) => p.click(`[data-pid="${id}"]`);
  const last = (col) => sql(`select ${col} from sales order by created_at desc limit 1`);
  const search = async (p, t) => { await p.fill("#posSearch", t); await idle(p, 250); };

  const p = await login("owner@shop.ph", "Alpha Store");
  await search(p, "Kape");
  ok(await p.locator(`[data-pid="${KAPE}"]`).count() === 1, "A store with 1,201 products shows all of them (server sends 1,000 at a time)");
  if (!(await p.locator(`[data-pid="${KAPE}"]`).count())) { sql("delete from products where name like 'Item %' and sku<>'S1'"); await p.reload(); await idle(p, 1500); if (await p.locator(".store-item").first().isVisible()) await p.click('.store-item:has-text("Alpha")'); await idle(p, 800); await search(p, "Kape"); }

  // shop details, printed on the receipts below
  await menu(p, "#settingsBtn"); await p.fill("#setShopName", "Tindahan ni Test"); await p.fill("#setFooter", "Salamat po!"); await p.click("#settingsSave"); await idle(p, 600); await closeAll(p);

  // cash sale with change
  await add(p); await p.click("#payBtn"); await p.fill("#cashTendered", "100"); await p.click("#completeSaleBtn"); await idle(p, 1200);
  ok(last("total||'/'||coalesce(tendered,0)||'/'||coalesce(change_amt,0)") === "65.00/100.00/35.00" || last("total||'/'||coalesce(tendered,0)||'/'||coalesce(change_amt,0)") === "65/100/35", "Cash sale stores total, tendered and change", last("total||'/'||coalesce(tendered,0)||'/'||coalesce(change_amt,0)"));
  // what goes on paper: the receipt, at the left edge, and nothing else of the app
  await p.click("#receiptPrint"); await idle(p, 150); await p.emulateMedia({ media: "print" });
  const box = await p.locator("#thermalReceipt").boundingBox(), paper = await p.evaluate(() => document.body.innerText);
  ok(box && box.x >= 0 && box.x < 5 && /Tindahan ni Test/.test(paper) && /TOTAL\s*₱65\.00/.test(paper) && /Salamat po!/.test(paper) && !/Settings/.test(paper), "Printed receipt shows the shop's details and the sale", JSON.stringify(box) + paper.slice(0, 80));
  await p.emulateMedia({ media: null });
  await closeAll(p);

  // e-wallet reference must not leak into the next customer's payment
  await add(p); await p.click("#payBtn"); await p.click('[data-pay="gcash"]'); await p.fill("#payRef", "GC-111"); await p.click("#completeSaleBtn"); await idle(p, 1200); await closeAll(p);
  await add(p); await p.click("#payBtn"); await p.click('[data-pay="gcash"]');
  ok((await p.inputValue("#payRef")) === "", "GCash reference is empty for the next customer", await p.inputValue("#payRef"));
  await p.click("#payClose"); p.dialogs = [undefined]; await p.click("#cartClearBtn"); await idle(p, 200);

  // fractions of a centavo must not block a sale
  const n0 = +sql("select count(*) from sales");
  for (const nm of ["a", "b", "c"]) { p.dialogs = [nm, "0.335"]; await p.click("#addCustomBtn"); await idle(p, 150); }
  await p.click("#payBtn"); await p.click("[data-exact]"); await idle(p, 1200);
  ok(+sql("select count(*) from sales") === n0 + 1, "Three items at 0.335 can be sold (centavo rounding)", (await p.textContent("#toast")));
  await closeAll(p);
  if (await p.locator("#cartClearBtn").isVisible()) { p.dialogs = [undefined]; await p.click("#cartClearBtn"); }

  // double tap on Complete while the held copy is slow to delete
  await add(p); p.dialogs = ["table 1"]; await p.click("#cartHoldBtn"); await idle(p, 700);
  await p.click("#heldBtn"); await p.click("[data-held-id]"); await idle(p, 200);
  await p.route(HELD, async (r) => { if (r.request().method() === "DELETE") await new Promise((z) => setTimeout(z, 1200)); r.continue(); });
  const n1 = +sql("select count(*) from sales");
  await p.click("#payBtn");
  await p.evaluate(() => { const b = document.querySelector("[data-exact]"); b.click(); b.click(); }); await idle(p, 600);
  ok(!(await p.locator("#completeSaleBtn").count()) && await p.locator("#payOverlay").isVisible(), "While a sale is being saved the payment window has nothing left to tap", await p.evaluate(() => document.getElementById("payOverlay").className + " | " + document.getElementById("payBody").textContent.slice(0, 80)));
  await p.evaluate(() => { const b = document.getElementById("payBtn"); if (b) b.click(); });
  await idle(p, 3500); await p.unroute(HELD);
  ok(+sql("select count(*) from sales") === n1 + 1, "Tapping Complete twice on a resumed sale records one sale", sql("select count(*) from sales") - n1);
  await closeAll(p);

  // held sale whose delete fails must not come back
  await add(p); p.dialogs = ["table 2"]; await p.click("#cartHoldBtn"); await idle(p, 700);
  await p.click("#heldBtn"); await p.click("[data-held-id]"); await idle(p, 200);
  await p.route(HELD, (r) => r.request().method() === "DELETE" ? r.abort() : r.continue());
  await p.click("#payBtn"); await p.click("[data-exact]"); await idle(p, 2500); await closeAll(p);
  const badge = await p.locator("#heldCount").isVisible();
  ok(!badge, "A paid held sale does not reappear when its delete fails");
  await p.unroute(HELD); await p.reload(); await idle(p, 2500);
  ok(sql("select count(*) from held_sales") === "0", "...and it is removed on the next load", sql("select count(*) from held_sales"));
  // same, but paid in the single-store version just before this device was updated
  const cols = "store_id,user_id,label,cart";
  const hid = sql(`insert into held_sales (${cols}) values ('a0000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','old one','[]') returning id`).split("\n")[0];
  await p.evaluate((id) => localStorage.setItem("inv.paidheld.v1.00000000-0000-0000-0000-00000000000a", JSON.stringify([id])), hid);
  await p.reload(); await idle(p, 2500);
  ok(sql("select count(*) from held_sales") === "0", "A held sale paid before the update does not come back after it", sql("select count(*) from held_sales"));
  await search(p, "Kape");

  // offline sale of a product that gets deleted before it syncs
  const soap = sql("insert into products (store_id,name,sku,quantity,price) values ('a0000000-0000-0000-0000-000000000001','Sabon','SBN',5,20) returning id").split("\n")[0];
  await p.reload(); await idle(p, 2500); await search(p, "Sabon"); await add(p, soap);
  await p.context().setOffline(true);
  await p.click("#payBtn"); await p.click("[data-exact]"); await idle(p, 600); await closeAll(p);
  sql(`delete from products where id='${soap}'`);
  await p.context().setOffline(false); await idle(p, 3500);
  ok(sql("select count(*) from sale_items where name='Sabon'") === "1", "Offline sale is kept although its product was deleted");
  await menu(p, "#salesBtn"); await idle(p, 900);
  ok((await p.locator(".review-note").count()) === 1 && /Sabon was deleted/.test(await p.textContent(".review-note")), "Sales list says why the sale needs a look");
  if (await p.locator("[data-reviewed]").count()) { await p.click("[data-reviewed]"); await idle(p, 500); }
  ok(sql("select count(*) from sales where needs_review") === "0", "Owner can mark it checked");
  await closeAll(p);

  // purchase order edited on a screen that is out of date
  await menu(p, "#restockBtn"); await idle(p, 700); await p.click("#newPOBtn"); await p.click("#poAddLineBtn");
  await p.selectOption(".po-line-prod", KAPE); await p.fill(".po-line-qty", "10"); await p.click("#poFormSaveBtn"); await idle(p, 900);
  const po = sql("select id from purchase_orders limit 1");
  await p.click(`[data-po-id="${po}"]`); await p.click("#poEditBtn"); await idle(p, 200);
  const q0 = +sql(`select quantity from products where id='${KAPE}'`);
  sql(`set role authenticated; set request.jwt.claim.sub='00000000-0000-0000-0000-00000000000a'; select receive_po('${po}')`);
  await p.click("#poFormSaveBtn"); await idle(p, 900);
  ok(sql(`select status from purchase_orders where id='${po}'`) === "received", "Saving an old copy of a received PO does not reopen it", sql(`select status from purchase_orders where id='${po}'`));
  ok(+sql(`select quantity from products where id='${KAPE}'`) === q0 + 10, "PO stock counted once");
  await closeAll(p); await closeAll(p);

  // duplicate barcode
  await p.click('[data-view="inventory"]'); await idle(p, 400);
  if (!(await p.locator("#f_name").isVisible())) await p.evaluate(() => { let e = document.getElementById("f_name"); while (e) { e.classList && e.classList.remove("hidden"); e = e.parentElement; } });
  await p.fill("#f_name", "Kape copy"); await p.fill("#f_sku", "4800000000011"); await p.fill("#f_quantity", "1"); await p.fill("#f_price", "1"); await p.click("#addBtn"); await idle(p, 900);
  ok(sql("select count(*) from products where sku='4800000000011'") === "1", "Adding a barcode that is already used is refused", sql("select count(*) from products where sku='4800000000011'"));

  // rename, switch store
  await menu(p, "#settingsBtn"); const hasRename = await p.locator("#setStoreName").count();
  if (hasRename) { await p.fill("#setStoreName", "Alpha Mart"); await p.click("#settingsSave"); await idle(p, 700); }
  ok(sql("select name from stores where id='a0000000-0000-0000-0000-000000000001'") === "Alpha Mart" && (await p.textContent("#storeName")) === "Alpha Mart", "Owner can rename the store in the app");
  await closeAll(p);
  await menu(p, "#suppliersBtn"); await idle(p, 600); await closeAll(p);
  await p.click("#switchStoreLink"); await idle(p, 900); await p.click('.store-item:has-text("Beta")'); await idle(p, 1200);
  await menu(p, "#suppliersBtn"); await idle(p, 700);
  ok(/Beta Supplier/.test(await p.textContent("#suppliersBody")), "After switching store the supplier list is that store's own", (await p.textContent("#suppliersBody")).trim().slice(0, 60));
  await closeAll(p);

  // cashier: shift open, sale, close with a shortage
  const c = await login("ana@shop.ph"); await search(c, "Kape");
  await c.click("#cashBtn"); await idle(c, 900); await c.fill("#cashStaff", "Ana"); await c.fill("#cashFloat", "500"); await c.click('[data-cash-act="start"]'); await idle(c, 900); await closeAll(c);
  await add(c); await c.click("#payBtn"); await c.click("[data-exact]"); await idle(c, 1300); await closeAll(c);
  await c.click("#cashBtn"); await idle(c, 900); await c.click('[data-cash-act="close"]'); await c.fill("#cashCounted", "545"); await c.click('[data-cash-act="saveclose"]'); await idle(c, 1200);
  ok(sql("select expected_cash::int||'/'||variance::int from cash_shifts") === "565/-20", "Cashier closes a shift: expected 565, short 20", sql("select expected_cash||'/'||variance from cash_shifts"));
  await closeAll(c);
  await menu(c, "#settingsBtn");
  ok(!(await c.locator("#setStoreName").isVisible()), "Cashier is not offered the store name field"); await closeAll(c);
  ok(errors.length === 0, "No script errors on any screen", errors.slice(0, 3).join(" | "));
  if (process.env.SHOT) { await c.screenshot({ path: process.env.SHOT }); }
  await browser.close();
  console.log(`${pass} passed, ${fail} failed`); process.exit(fail ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(2); });
