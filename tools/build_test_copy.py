#!/usr/bin/env python3
"""Builds the test copy: both apps, joined only to the Supabase TEST project.

  python3 tools/build_test_copy.py OUT_DIR

It is served from the same website as the live shop (…/Inventory-Tracker/test/), so it
must not share anything with it: its own database, its own names in the browser's storage,
its own offline copy, and a red bar on every screen.
"""
import re, shutil, sys
from pathlib import Path
LIVE, TEST = "wsgjlxvvigyphdrgotop", "bkhmaqndjkrlxzipzqjq"
LIVE_KEY, TEST_KEY = "sb_publishable_i6Nyik-bNZdyljM1E2t2xQ_LBduKrrz", "sb_publishable_cLT08jk6IkqJdbEou_vu8g_-c0bTx0h"
root, out = Path(__file__).resolve().parent.parent, Path(sys.argv[1])
BAR = ('<style>#testCopy{position:fixed;left:0;right:0;top:0;z-index:99999;background:#b3261e;color:#fff;font:700 12px sans-serif;'
       'text-align:center;padding:3px;pointer-events:none}@media screen{html{padding-top:22px}}@media print{#testCopy{display:none}}</style>'
       '<div id="testCopy">TEST COPY: made-up data only. Not the live shop.</div>')
# A till that opens this page before it has the updated live app would keep this page as its offline
# copy of the shop. Put the real one back.
HEAL = """<script>/* TEST COPY: repair the live app's offline copy if this page got into it */
setTimeout(function () { if (window.caches) caches.keys().then(function (ks) { ks.forEach(function (k) {
  if (k.indexOf("inventory-shell-") !== 0) return;
  caches.open(k).then(function (c) { var live = new URL("LIVE_PATH", location.href).href;
    c.match(live).then(function (r) { return r ? r.text() : ""; }).then(function (t) {
      if (t.indexOf('id="testCopy"') < 0) return;
      return fetch(live + "?fresh=" + Date.now()).then(function (f) { if (f.ok) return c.put(live, f); }); }); }); }); }); }, 3000);
</script>"""

def page(src, dst, live_path, title):
    s = (root / src).read_text()
    s = s.replace(LIVE, TEST).replace(LIVE_KEY, TEST_KEY)
    s = re.sub(r'(["\'])(inv|restock)\.(?=[a-z])', r'\1test.\2.', s)
    s = re.sub(r"<title>.*?</title>", "<title>TEST COPY - " + title + "</title>", s, count=1)
    s = re.sub(r"(<body[^>]*>)", lambda m: m.group(1) + "\n" + BAR, s, count=1)
    s = s.replace("</body>", HEAL.replace("LIVE_PATH", live_path) + "\n</body>")
    assert LIVE not in s and LIVE_KEY not in s and TEST in s and TEST_KEY in s, src
    assert not re.search(r'["\'](inv|restock)\.[a-z]', s), src
    (out / dst).parent.mkdir(parents=True, exist_ok=True)
    (out / dst).write_text(s)

page("index.html", "index.html", "../index.html", "Inventory &amp; POS")
page("restock/index.html", "restock/index.html", "../../index.html", "Restocking")
for f in ("icon-192.png", "icon-512.png", "restock/icon-192.png", "restock/icon-512.png"):
    shutil.copy(root / f, out / f)
for f in ("manifest.json", "restock/manifest.json"):
    s = (root / f).read_text()
    (out / f).write_text(re.sub(r'"((?:short_)?name)": "', r'"\1": "TEST ', s))
sw = (root / "sw.js").read_text()
assert sw.count('"inventory-shell-') == 2
sw, n = re.subn(r"  // the test copy lives.*?\n.*?/test/.*?return;\n", "", sw)     # that rule is for the shop's own worker
assert n == 1 and "/test/" not in sw
(out / "sw.js").write_text(sw.replace('"inventory-shell-', '"test-shell-'))
