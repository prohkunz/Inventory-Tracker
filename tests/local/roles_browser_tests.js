// Cashier, restocking and owner in the real apps, checked against the database.
// Runs after browser_tests.js on the same throwaway database.
const { chromium } = require("playwright");
const { execFileSync } = require("child_process");
const sql = (q) => execFileSync("psql", ["-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-d", process.env.DB, "-c", q]).toString().trim();
const BASE = "http://127.0.0.1:" + process.env.PORT, KAPE = "10000000-0000-0000-0000-000000000001", ST = "a0000000-0000-0000-0000-000000000001";
let pass = 0, fail = 0;
const ok = (c, label, extra) => { c ? pass++ : fail++; console.log((c ? "PASS: " : "FAIL: ") + label + (c || extra === undefined ? "" : "  [" + extra + "]")); };
const owner = (q) => sql(`set role authenticated; set request.jwt.claim.sub='00000000-0000-0000-0000-00000000000a'; ${q}`);

(async () => {
  const browser = await chromium.launch();
  const errors = [];
  async function page(opts, path = "/") {
    const ctx = await browser.newContext({ timezoneId: "Asia/Manila", serviceWorkers: "block", ...opts });
    const p = await ctx.newPage(); p.api = [];
    p.on("pageerror", (e) => errors.push(e.message)); p.on("dialog", (d) => d.accept());
    p.on("response", async (r) => { if (/rest\/v1/.test(r.url())) p.api.push(await r.text().catch(() => "")); });
    await p.route(/cdn\.jsdelivr\.net.*supabase/, (r) => r.fulfill({ path: process.env.SUPABASE_JS, contentType: "text/javascript", headers: { "access-control-allow-origin": "*" } }));
    await p.route(/fonts\.g/, (r) => r.abort());
    await p.addInitScript((u) => { localStorage.setItem("inv.cfg.v1", JSON.stringify({ url: u, key: "anon" })); localStorage.setItem("inv.settings.v1", '{"autoPrint":false}'); }, BASE);
    await p.goto(BASE + path); return p;
  }
  const idle = (p, ms = 500) => p.waitForTimeout(ms);
  const menu = async (p, id) => { if (await p.locator("#menuBtn").isVisible()) await p.click("#menuBtn"); await p.click(id); };
  const shot = (p, n) => process.env.SHOTS ? p.screenshot({ path: `${process.env.SHOTS}/${n}.png` }) : null;
  const main = async (email, opts) => { const p = await page(opts); await p.fill("#authEmail", email); await p.fill("#authPassword", "x"); await p.click("#authBtn"); await idle(p, 2500); return p; };
  const tablet = { viewport: { width: 1180, height: 820 }, hasTouch: true }, phone = { viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true };

  sql(`update products set quantity=50 where id='${KAPE}'; insert into products (id,store_id,name,sku,quantity,price,cost_price) values ('10000000-0000-0000-0000-000000000002','${ST}','Gatas','4800000000028',5,40,33.77);
       insert into purchase_orders (id,store_id,supplier_name) values ('50000000-0000-0000-0000-0000000000b1','${ST}','Alpha Supplier');
       insert into purchase_order_items (po_id,store_id,product_id,name,quantity_ordered,unit_cost) values ('50000000-0000-0000-0000-0000000000b1','${ST}','${KAPE}','Kape',24,46),('50000000-0000-0000-0000-0000000000b1','${ST}','10000000-0000-0000-0000-000000000002','Gatas',12,33.77)`);

  // ---- cashier on a touch tablet
  const c = await main("ana@shop.ph", tablet);
  ok(!(await c.locator(".view-tabs").isVisible()) && !(await c.locator("#historyBtn").isVisible()) && !(await c.locator("#restockBtn").isVisible()), "Cashier has no inventory, history or restock buttons");
  await c.evaluate(() => localStorage.setItem("inv.view", "inventory")); await c.reload(); await idle(c, 2500);
  ok(await c.locator("#posView").isVisible() && !(await c.locator("#inventoryView").isVisible()), "Cashier always lands on the selling screen");
  await c.fill("#posSearch", "Kape"); await idle(c); await c.tap(`[data-pid="${KAPE}"]`); await c.tap(`[data-pid="${KAPE}"]`);
  const small = await c.evaluate(() => [...document.querySelectorAll("#appScreen button")].filter((b) => b.offsetParent).map((b) => [b.textContent.trim(), b.getBoundingClientRect()]).filter(([, r]) => r.width < 43.5 || r.height < 43.5).map(([t]) => t));
  ok(small.length === 0, "On a touch screen every button is at least 44px", small.join(","));
  const spill = await c.evaluate(() => { const cart = document.querySelector(".pos-cart").getBoundingClientRect(); return [...document.querySelectorAll(".cart-line *")].some((e) => e.getBoundingClientRect().right > cart.right); });
  ok(!spill, "The cart line fits inside the cart"); await shot(c, "cashier-tablet");
  await c.tap("#payBtn"); await c.tap("[data-exact]"); await idle(c, 1500);
  ok(sql("select total::int||'/'||(select unit_cost::int from sale_items where sale_id=s.id) from sales s order by created_at desc limit 1") === "130/" + sql(`select cost_price::int from products where id='${KAPE}'`), "Cashier sells by touch and the server fills in the cost");
  await c.keyboard.press("Escape"); await c.reload(); await idle(c, 2500);
  await menu(c, "#salesBtn"); await idle(c, 900); ok(/Kape/.test(await c.textContent("#salesBody")), "Cashier can open past sales"); await c.click("#salesClose").catch(() => c.keyboard.press("Escape"));
  await menu(c, "#zreportBtn"); await idle(c, 900); const z = await c.textContent("#zreportBody");
  ok(/Net Sales/.test(z) && !/Profit/.test(z), "Cashier's Z-report has no profit line");
  ok(!/unit_cost|cost_price|cost_snapshot/.test(c.api.join("")), "No cost is ever sent to the cashier's device");

  // ---- owner signs out, cashier takes over the same till: no costs left behind
  const o = await main("owner@shop.ph", { viewport: { width: 1280, height: 1000 } });
  if (await o.locator(".store-item").first().isVisible()) { await o.click(".store-item >> nth=0"); await idle(o, 2500); }
  ok(!(await o.evaluate(() => document.body.classList.contains("touch"))), "With a mouse the compact layout stays");
  await o.fill("#posSearch", "Kape"); await idle(o); await o.click(`[data-pid="${KAPE}"]`);
  const tops = await o.evaluate(() => [...document.querySelector(".cart-line").children].map((e) => { const r = e.getBoundingClientRect(); return Math.round(r.top + r.height / 2); }));
  ok(Math.max(...tops) - Math.min(...tops) < 6, "The remove button sits on the same line as its item", tops.join());

  // ---- restocking on a phone
  const m = await main("stan@shop.ph", phone);
  ok(/\/restock\/$/.test(m.url()) && await m.locator("#home").isVisible(), "A restocking login that opens the till is sent to the restocking app", m.url());
  ok(/Alpha Supplier/.test(await m.textContent("#orders")), "It lists deliveries on order"); await shot(m, "restock-home");
  await m.tap("[data-order]"); await idle(m);
  ok(await m.evaluate(() => document.activeElement.id) === "scan", "The scan box is ready without tapping");
  const scan = async (code, enter = true) => { await m.keyboard.type(code); if (enter) await m.keyboard.press("Enter"); await idle(m, enter ? 80 : 600); };
  for (let i = 0; i < 3; i++) await scan("4800000000011");
  await scan("4800000000028", false); await scan("999111");
  const row = (n) => m.locator(".line", { hasText: n });
  ok((await row("Kape").locator(".n").textContent()) === "3", "Three scans count three", await row("Kape").locator(".n").textContent());
  ok((await row("Gatas").locator(".n").textContent()) === "1", "A scanner that sends no Enter also works");
  ok((await row("Unknown").count()) === 1, "An unknown barcode is kept aside");
  await row("Kape").locator(".n").tap(); for (const k of ["2", "2"]) await m.tap(`[data-k="${k}"]`); await shot(m, "restock-pad"); await m.tap("#padOk"); await idle(m, 200);
  await shot(m, "restock-count");
  await row("Gatas").locator(".n").tap(); await m.tap('[data-k="1"]'); await m.tap('[data-k="2"]'); await m.tap("#padOk");
  await m.reload(); await idle(m, 1800); ok(await m.locator("#resume").isVisible() && /35 items/.test(await m.textContent("#resume")), "An unfinished count survives closing the app", await m.textContent("#resume"));
  await m.tap("#resume"); await m.tap("#finish"); await m.fill("#note", "one box wet");
  const q0 = +sql(`select quantity from products where id='${KAPE}'`);
  await m.context().setOffline(true); await m.tap("#send"); await idle(m, 1500);
  ok(/saved on this device/.test(await m.textContent("#sendMsg")), "Without internet the count is kept", await m.textContent("#sendMsg"));
  await m.context().setOffline(false);
  // the server records it but the answer is lost
  await m.route(/receive_stock/, async (r) => { await r.fetch(); await r.abort(); }); await m.tap("#send"); await idle(m, 1200); await m.unroute(/receive_stock/);
  await m.tap("#sendOver [data-close]"); await scan("4800000000011");
  ok((await row("Kape").locator(".n").textContent()) === "22" && /sent but no answer/.test(await m.textContent("#scanMsg")), "After a lost answer nothing can be added to that count", await m.textContent("#scanMsg"));
  await m.reload(); await idle(m, 1800); await m.tap("#resume"); await scan("4800000000011");
  ok((await row("Kape").locator(".n").textContent()) === "22", "It stays locked after closing the app"); await m.tap("#finish");
  await m.tap("#send"); await idle(m, 1800);
  ok(+sql(`select quantity from products where id='${KAPE}'`) === q0 + 22 && sql("select count(*) from stock_receipts") === "1", "Sending again after a lost answer adds the stock once", sql(`select quantity from products where id='${KAPE}'`) + " from " + q0);
  ok(/Count sent/.test(await m.textContent("#homeMsg")) && !/Alpha/.test(await m.textContent("#orders")), "The delivery leaves the list");
  ok(!/cost|"price|quantity|expected/.test(m.api.join("")), "No cost, price or expected amount is sent to the restocking device");
  await m.tap("#free"); await idle(m, 200); await m.tap("#find"); await m.fill("#findQ", "gat"); await idle(m, 200); await m.tap("[data-pid]"); await m.tap('[data-k="6"]'); await m.tap("#padOk"); await idle(m, 200);
  await m.tap("#finish"); await m.tap("#send"); await idle(m, 1500);
  ok(sql("select quantity from products where name='Gatas'") === "23", "Delivery without an order, found by name", sql("select quantity from products where name='Gatas'"));

  // ---- cashier opens the restocking app
  const x = await page(phone, "/restock/"); await x.fill("#email", "ana@shop.ph"); await x.fill("#pw", "x"); await x.tap("#go"); await idle(x, 1200);
  ok(/isn't set up for restocking/.test(await x.textContent("#stores")), "A cashier login can't use the restocking app");

  // ---- a login that restocks in one store and sells in another
  sql(`insert into stores (id,name) values ('a0000000-0000-0000-0000-0000000000f2','Second Shop'); insert into store_members (store_id,user_id,role) values ('a0000000-0000-0000-0000-0000000000f2','00000000-0000-0000-0000-00000000000c','stock')`);
  const y = await main("ana@shop.ph", tablet); if (await y.locator("#storeScreen").isHidden()) await y.click("#switchStoreLink"); await idle(y);
  await y.click('[data-store="a0000000-0000-0000-0000-0000000000f2"]'); await idle(y, 1200); const at = y.url();
  await y.goto(BASE + "/"); await idle(y, 2500);
  ok(/restock\/$/.test(at) && !/restock/.test(y.url()) && await y.locator("#storeScreen").isVisible(), "It can get back to the till after restocking", at + " then " + y.url());
  sql("delete from stores where id='a0000000-0000-0000-0000-0000000000f2'");

  // ---- prices written the way people write them
  await o.setInputFiles("input[type=file]", { name: "p.csv", mimeType: "text/csv", buffer: Buffer.from('Name,Quantity,Unit Price,Cost Price\nCsvA,"1,200","\u20b11,250.00",PHP 900\nCsvB,3,45.50,\nCsvC,3,forty,2\nCsvD,-2,"1,5",1\nCsvE,-2,10,1\n') }); await idle(o, 1800);
  const csv = sql("select string_agg(name||' '||quantity||' '||price::float||' '||cost_price::float, '; ' order by name) from products where name like 'Csv%'");
  ok(csv === "CsvA 1200 1250 900; CsvB 3 45.5 0; CsvE 0 10 1", "Import reads commas and peso signs and leaves out what isn't a number", csv);

  // ---- owner sees the differences and hands out roles
  await menu(o, "#restockBtn"); await idle(o, 1200); const rb = await o.textContent("#restockBody");
  ok(/Kape: 22 counted, 24 ordered \(−2\)/.test(rb) && /stan@shop\.ph/.test(rb) && /one box wet/.test(rb) && /999111/.test(rb), "Owner sees who counted, the shortage, the note and the unknown barcode", rb.slice(0, 300));
  ok(/No purchase order to compare with: Gatas \+6/.test(rb), "Owner sees what came without an order"); await shot(o, "owner-deliveries");
  await o.click("[data-receipt-ok] >> nth=0"); await idle(o, 600);
  ok(sql("select count(*) from stock_receipts where needs_review") === "1", "Owner marks a delivery checked");
  await o.click("#restockClose"); await menu(o, "#teamBtn"); await idle(o, 900);
  await o.selectOption('[data-team-role="00000000-0000-0000-0000-00000000000c"]', "stock"); await idle(o, 900);
  ok(sql("select role from store_members where user_id='00000000-0000-0000-0000-00000000000c'") === "stock", "Owner changes a login from cashier to restocking"); await shot(o, "owner-team");
  ok(errors.length === 0, "No script errors on any screen", errors.slice(0, 3).join(" | "));
  await browser.close(); console.log(`${pass} passed, ${fail} failed`); process.exit(fail ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(2); });
