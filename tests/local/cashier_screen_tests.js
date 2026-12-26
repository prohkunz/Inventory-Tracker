// The selling screen: total and Pay always in view, payment steps, scanning, large catalogues.
// Runs last on the same throwaway database.
const { chromium } = require("playwright");
const { execFileSync } = require("child_process");
const sql = (q) => execFileSync("psql", ["-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-d", process.env.DB, "-c", q]).toString().trim();
const BASE = "http://127.0.0.1:" + process.env.PORT, KAPE = "10000000-0000-0000-0000-000000000001", ST = "a0000000-0000-0000-0000-000000000001";
let pass = 0, fail = 0;
const ok = (c, label, extra) => { c ? pass++ : fail++; console.log((c ? "PASS: " : "FAIL: ") + label + (c || extra === undefined ? "" : "  [" + extra + "]")); };

(async () => {
  const browser = await chromium.launch();
  const errors = [];
  sql(`update store_members set role='cashier' where user_id='00000000-0000-0000-0000-00000000000c'; update products set quantity=50 where id='${KAPE}'`);
  async function till(opts) {
    const ctx = await browser.newContext({ timezoneId: "Asia/Manila", serviceWorkers: "block", ...opts });
    const p = await ctx.newPage(); p.answers = [];
    p.on("pageerror", (e) => errors.push(e.message)); p.on("dialog", (d) => d.accept(p.answers.shift()));
    await p.route(/cdn\.jsdelivr\.net/, (r) => r.fulfill({ path: process.env.SUPABASE_JS, contentType: "text/javascript" }));
    await p.route(/fonts\.g/, (r) => r.abort());
    await p.addInitScript((u) => { localStorage.setItem("inv.cfg.v1", JSON.stringify({ url: u, key: "anon" })); localStorage.setItem("inv.settings.v1", '{"autoPrint":false}'); }, BASE);
    await p.goto(BASE); await p.fill("#authEmail", "ana@shop.ph"); await p.fill("#authPassword", "x"); await p.click("#authBtn");
    await p.waitForSelector(".product-tile", { timeout: 30000 }); return p;
  }
  const idle = (p, ms = 300) => p.waitForTimeout(ms);
  const scan = async (p, code) => { await p.keyboard.type(code); await p.keyboard.press("Enter"); await idle(p, 80); };
  const last = (c) => sql(`select ${c} from sales order by created_at desc limit 1`);
  const pays = () => sql("select string_agg(method||':'||amount::int||':'||coalesce(tendered::int::text,'-'),',' order by method) from payments where sale_id=(select id from sales order by created_at desc limit 1)");
  // every visible Pay button is inside the window, and the page doesn't scroll sideways
  const payInView = (p) => p.evaluate(() => {
    const b = [...document.querySelectorAll(".pay-now")].map((e) => e.getBoundingClientRect()).filter((r) => r.height > 0);
    return b.length === 1 && b[0].top >= 0 && b[0].bottom <= innerHeight && b[0].right <= innerWidth && document.documentElement.scrollWidth <= innerWidth; });

  const sizes = { "till 1366x768": [1366, 768, false], "touch till 1366x768": [1366, 768, true], "landscape tablet": [1180, 820, true], "portrait tablet": [820, 1180, true], "phone": [390, 844, true], "small phone": [360, 640, true] };
  await Promise.all(Object.entries(sizes).map(async ([name, [width, height, hasTouch]]) => {
    const p = await till({ viewport: { width, height }, hasTouch });
    const ids = await p.$$eval(".product-tile:not([disabled])", (e) => e.map((x) => x.dataset.pid));
    for (const id of ids.slice(0, 3)) await p.click(`[data-pid="${id}"]`);
    const three = await payInView(p);
    for (const id of ids.slice(3, 30)) await p.click(`[data-pid="${id}"]`);
    const thirty = await payInView(p), small = width <= 880;
    if (small) { await p.click("#barCart"); await idle(p, 100); }
    const row = await p.evaluate(() => { const l = document.querySelector(".cart-line.latest").getBoundingClientRect(), b = document.querySelector(".cart-items").getBoundingClientRect(); return l.height > 0 && l.top >= b.top - 1 && l.bottom <= b.bottom + 1; });
    ok(three && thirty && await payInView(p), `${name}: total and Pay stay in view with 3 and 30 items`, [three, thirty]);
    ok(row, `${name}: the item just added is in view`);
    await p.click(small ? "#barPay" : "#payBtn"); await idle(p, 100);
    const f = await p.evaluate(() => document.querySelector("#completeSaleBtn").getBoundingClientRect().bottom <= innerHeight);
    ok(f, `${name}: Complete Sale is in view in the payment window`);
    await p.context().close();
  }));

  // ---- payment steps on a till with a mouse
  const p = await till({ viewport: { width: 1366, height: 768 } });
  for (let i = 0; i < 3; i++) await scan(p, "4800000000011");
  ok(/Cart · 3 items/.test(await p.textContent("#cartTitle")) && await p.locator(".cart-line").count() === 1, "Three quick scans make one line of three");
  await p.click("#payBtn"); await p.click("[data-exact]"); await idle(p, 1500);
  ok(last("total::int") === "195" && pays() === "cash:195:195", "Pay, then Exact, records the cash sale", pays());
  ok(await p.locator("#receiptOverlay").isVisible() && !(await p.locator("#payOverlay").isVisible()), "The receipt opens and the payment window closes");
  await scan(p, "4800000000011");
  ok(!(await p.locator("#receiptOverlay").isVisible()) && /1 item$/.test(await p.textContent("#cartTitle")), "Scanning the next customer's item puts the receipt away");

  await p.click("#payBtn");
  ok(await p.locator("#completeSaleBtn").isDisabled(), "Cash can't be completed before an amount is given");
  await p.fill("#cashTendered", "50"); ok(await p.locator("#completeSaleBtn").isDisabled(), "Too little cash can't be completed");
  await p.click('[data-quick="100"]');
  ok(/35\.00/.test(await p.textContent(".cash-row .change")) && +sql("select count(*) from sales where total=65 and tendered=100 and created_at>now()-interval '20 seconds'") === 0, "₱100 shows the change and waits");
  await p.click("#completeSaleBtn"); await idle(p, 1500); ok(pays() === "cash:65:100", "...then Complete records it", pays()); await p.keyboard.press("Escape");

  await scan(p, "4800000000011"); await p.click("#payBtn"); await p.fill("#cashTendered", "40"); await p.click("#addPaymentBtn");
  ok(/25\.00/.test(await p.textContent(".pay-due .val")), "Split payment: the rest is shown as still to pay");
  await p.click('[data-pay="gcash"]'); await p.fill("#payRef", "GC-9"); await p.click("#completeSaleBtn"); await idle(p, 1500);
  ok(pays() === "cash:40:40,gcash:25:-" && sql("select reference from payments where method='gcash' order by created_at desc limit 1") === "GC-9", "Cash and GCash are both recorded", pays()); await p.keyboard.press("Escape");

  // a scan while the payment window is open changes what is owed
  await scan(p, "4800000000011"); await p.click("#payBtn"); await p.fill("#cashTendered", "65"); await idle(p, 200); await scan(p, "4800000000011");
  ok(!(await p.locator("#payOverlay").isVisible()) && /130\.00/.test(await p.textContent("#payBtn")), "A scan during payment adds the item and closes the payment window", await p.textContent("#payBtn"));
  await p.click("#payBtn"); ok(await p.inputValue("#cashTendered") === "", "...and the old cash amount is gone"); await p.click("#payClose");
  p.answers = ["10%", "Promo"]; await p.click("#saleDiscountBtn");
  ok(/117\.00/.test(await p.textContent("#payBtn")) && /Promo/.test(await p.textContent(".cart-totals")), "A sale discount shows above Pay");

  // the server refuses the sale: nothing is lost and it can be tried again
  await p.route(/record_sale_v3/, (r) => r.fulfill({ status: 400, contentType: "application/json", body: '{"code":"P0001","message":"Refused for the test"}' }));
  const n = sql("select count(*) from sales"); await p.click("#payBtn"); await p.click("[data-exact]"); await idle(p, 600); await p.unroute(/record_sale_v3/);
  ok(sql("select count(*) from sales") === n && await p.locator("#completeSaleBtn").isEnabled() && await p.locator(".cart-line").count() === 1, "A refused sale keeps the cart and the payment");
  await p.click("#completeSaleBtn"); await idle(p, 1500); ok(last("total::int") === "117" && pays() === "cash:117:117", "...and Complete sends it again, once", pays()); await p.keyboard.press("Escape");

  // another till's sale redraws the screen while the cashier types
  await scan(p, "4800000000011"); await p.click("#payBtn"); await p.fill("#cashTendered", "10"); await p.focus("#cashTendered");
  await p.evaluate(() => window.dispatchEvent(new Event("online"))); await idle(p, 900); await p.keyboard.type("0");
  ok(await p.inputValue("#cashTendered") === "100", "Typing the cash amount survives a refresh", await p.inputValue("#cashTendered"));
  await p.keyboard.press("Escape"); ok(!(await p.locator("#payOverlay").isVisible()), "Escape closes the payment window");
  await p.context().close();

  // ---- phone, start to finish
  const m = await till({ viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true });
  ok(await m.locator("#barPay").isDisabled(), "Phone: Pay is off while the cart is empty");
  await m.fill("#posSearch", "Kape"); await idle(m); await m.tap(`[data-pid="${KAPE}"]`); await m.tap("#barCart"); await m.tap('[data-cact="inc"]');
  ok(/2 items/.test(await m.textContent("#barCart")) && /130\.00/.test(await m.textContent("#barPay")), "Phone: changing the cart updates the bar");
  await m.tap("#barPay"); await m.tap("[data-exact]"); await idle(m, 1500);
  ok(last("total::int") === "130" && !(await m.evaluate(() => document.body.classList.contains("cart-open"))), "Phone: Pay, then Exact, records the sale and returns to the products");
  await m.context().close();

  // ---- a supermarket-size catalogue
  sql(`insert into products (store_id,name,sku,quantity,price,cost_price,created_at) select '${ST}','Bulk '||g,'B'||g,20,10,7,now()-interval '2 days' from generate_series(1,8800) g`);
  const big = await till({ viewport: { width: 1366, height: 768 }, hasTouch: true }); await idle(big, 1500);
  const tiles = await big.locator(".product-tile").count();
  ok(tiles === 120 && /more products/.test(await big.textContent(".grid-more")), "10,000 products: only the first part is drawn", tiles);
  await big.click("#gridMore"); ok(await big.locator(".product-tile").count() === 240, "Show more adds to it");
  const ms = await big.evaluate(async () => { const t = performance.now(); document.querySelector(".product-tile:not([disabled])").click(); await new Promise((r) => requestAnimationFrame(() => setTimeout(r, 0))); return Math.round(performance.now() - t); });
  ok(ms < 300, `10,000 products: adding an item takes ${ms} ms`);
  await scan(big, "B8799"); ok(/Bulk 8799/.test(await big.textContent("#cartContent")), "10,000 products: a product that isn't drawn can still be scanned");
  await big.fill("#posSearch", "Bulk 8800"); await idle(big); ok(await big.locator(".product-tile").count() === 1, "...and found by name");

  ok(errors.length === 0, "No script errors on any screen", errors.slice(0, 3).join(" | "));
  await browser.close(); console.log(`${pass} passed, ${fail} failed`); process.exit(fail ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(2); });
