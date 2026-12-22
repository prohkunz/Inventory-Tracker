# Inventory Tracker — Setup Guide (multi-store cloud)

The app is one cloud service that many stores share. You (the operator) run **one** Supabase project and **one** GitHub Pages site. Each customer opens the same web address, creates a login, names their store, and invites their own staff. Every store sees only its own data — the database enforces this, not the app.

**Who can do what in a store**

| Role | Can do |
|---|---|
| Owner | Everything, including the team and changing roles |
| Manager | Products, prices, stock, suppliers, purchase orders, voids, reports; invite cashiers |
| Cashier | Sell, park/resume sales, open and close cash shifts, paid in/out |

---

## Part A — Update the live database (one time)

Do this once, **before** uploading the new `index.html`.

1. In Supabase, open the **Inventory Tracker** project → **SQL Editor** → **New query**.
2. Open `migrations/20261105_multi_store.sql`, copy all of it, paste, click **Run**. It runs as one step: if anything fails, nothing changes. It is also safe to run twice.
3. What it does to your existing data: creates a store called **My Store** with you as owner and moves every existing product, sale, shift and supplier into it. Nothing is deleted. You can rename the store in the database later (`stores` table) — renaming from the app is a later phase.

> `schema.sql` is the full database in one file, for building a **new, empty** project (for example a test copy). Don't run it on the live project — use the migration above.

## Part B — Supabase settings that matter now

In the Supabase dashboard of the Inventory Tracker project:

- **Authentication → Sign In / Providers → Email → "Confirm email": ON.** This is required now. Staff join a store by signing up with the email they were invited with; confirmation proves they own that email. With it off, anyone could claim an invite by typing someone else's email.
- **Authentication → Attack Protection → Leaked password protection: ON** (flagged by Supabase's security check).
- **Authentication → URL Configuration → Site URL:** your GitHub Pages address, so confirmation emails link back to the app.

The app has the project address and publishable key built in, so customers never paste keys. (Your own devices that still have keys saved keep working; the sign-in screen's "Use a different database (advanced)" link clears them.)

---

## Part C — Host the app on GitHub Pages

This gives the app a web address so your other devices can reach it.

**1. Create a GitHub account** at [github.com](https://github.com) if you don't have one (free).

**2. Create a repository**

- Click the **+** in the top right → **New repository**.
- Name it something like `inventory` and set it to **Public** (Pages is free for public repos).
- Click **Create repository**.

**3. Rename the app file — this step is critical**

Before uploading anything, rename `inventory-tracker.html` on your computer to exactly **`index.html`** (lowercase, no extra extension like `.html.html`).

GitHub Pages serves the page at your bare URL (`yourname.github.io/inventory/`) **only** if a file named `index.html` exists. If you skip this rename, the URL will return a "404 — File not found" error on every device.

**4. Upload the files**

- On the new repo page, click **uploading an existing file**.
- Drag in **all five** of these files together:
  - `index.html` (the renamed app — double-check it's not still called `inventory-tracker.html`)
  - `manifest.json`
  - `sw.js`
  - `icon-192.png`
  - `icon-512.png`
- Keep them all at the top level of the repo — don't put them in a folder.
- Click **Commit changes**.
- On your repo's main page, confirm you can see `index.html` listed (not `inventory-tracker.html`).

**5. Turn on GitHub Pages**

- In the repo, go to **Settings** → **Pages** (left sidebar).
- Under **Branch**, pick `main` and the `/ (root)` folder, then **Save**.
- Wait 1–2 minutes. The page will then show your live address, something like:
  `https://yourname.github.io/inventory/`

**6. Verify it actually works — do this before moving on**

- Open the live URL in your browser. You should see the app's sign-in screen — that means the deployment is working.
- If you instead get a **404 page**, the two usual causes are: (a) your file isn't named exactly `index.html` — go back to step 3 and rename it in the repo; or (b) you're typing the URL with the wrong capitalization. GitHub Pages is **case-sensitive**: `yourname.github.io/Inventory/` and `yourname.github.io/inventory/` are different URLs. Copy the URL straight from the Settings → Pages screen and use it exactly.
- Try the same URL on a second device (phone, another computer) to make sure it loads everywhere. If it loads on one device but 404s on another, check the capitalization first, then try the failing device in a private/incognito window to rule out cache.

Bookmark the URL on every device once it loads cleanly.

---

## Part D — Install it as an app (one-tap launch)

Once it's hosted, you can install the app so it lives as an icon on your home screen or desktop — tap it and it opens fullscreen, with no browser bar, just like a normal app. It also launches instantly and shows your last-synced data even with no connection.

**On Android / Chrome / Edge (phone or computer)**

- Open your GitHub Pages URL and sign in.
- An **⬇ Install app** button appears in the top toolbar — tap it and confirm.
- (Your browser may also show its own install icon in the address bar.)

**On iPhone / iPad (Safari)**

- Safari doesn't show an in-app button, so install it manually: open the URL, tap the **Share** button, then **Add to Home Screen**, then **Add**.

That's it — the crate icon is now on your home screen or desktop. Open it once a day with a single tap; you stay signed in between visits, so there's no logging in each time.

---

## Part E — Keep the project awake (free plan only)

A free Supabase project pauses itself after 7 days with no database activity. Your data is never lost — a paused project just needs a one-click restore and takes about 30 seconds to wake up — but for daily use it's nicer to avoid the pause entirely. This step adds a small automated task that pings the database once a day.

**1. The heartbeat table is already set up.** The `keep_alive` table already exists in the live project (and `schema.sql` creates it for new projects).

**2. Add the workflow file to your repo**

- In your GitHub repo, click **Add file** → **Create new file**.
- In the filename box, type exactly: `.github/workflows/keep-alive.yml`
  (typing the slashes automatically creates the folders).
- Open the included `keep-alive.yml` file, copy everything in it, and paste it in.
- Click **Commit changes**.

**3. Give the workflow your Supabase keys**

The `keep-alive.yml` file in your repo is public — anyone visiting your repo can read it. So you can't paste your Supabase URL and key directly into it. Instead, GitHub stores those values privately as **repository secrets**, and the workflow looks them up by name when it runs (you'll see `${{ secrets.SUPABASE_URL }}` and `${{ secrets.SUPABASE_KEY }}` inside the yml — those are placeholders).

You need to add **two** secrets, one at a time:

- Open your repo on GitHub. Click **Settings** at the top of the repo.
- In the left sidebar, find **Secrets and variables** and click it. A small menu opens underneath — click **Actions**.
- Click the green **New repository secret** button.
  - In the **Name** field, type exactly: `SUPABASE_URL` (uppercase, with an underscore).
  - In the **Value** field, paste your Supabase project URL (your project URL).
  - Click **Add secret**.
- You'll be back on the secrets page. Click **New repository secret** again to add the second one.
  - In the **Name** field, type exactly: `SUPABASE_KEY`.
  - In the **Value** field, paste your publishable/anon key.
  - Click **Add secret**.

When you're done, the secrets page will list both names. The values themselves are hidden — that's expected and means it worked.

**4. Test it**

- Go to the **Actions** tab in your repo, click **Keep Supabase Awake**, then **Run workflow**.
- After a few seconds it should show a green check. You can also open the `keep_alive` table in Supabase and watch the `last_ping` time update.

From now on it runs by itself every day. The pause timer never reaches zero, so the app is always instant.

> **One caveat:** GitHub automatically disables scheduled workflows in a repo that gets **no commits for 60 days**. If you go that long without updating the app, the daily ping stops. Easy fixes: it re-enables the moment you commit anything, or you can just open the **Actions** tab and click **Run workflow** by hand. And even in the worst case, a paused project is one click to restore — no data is lost.

---

## Adding a customer store

Nothing to do on your side. The customer opens the app's web address → **Create account** → confirms the email → signs in → types the store name → **Create store**. They land in an empty store with a "Main drawer" ready.

## Adding staff to a store

Owner (or manager, for cashiers) → **👥 Team** → enter the person's email → pick the role → **Send invite**. The app does not send an email itself; tell the person to open the app's address, create a login **with that exact email**, confirm it, and sign in. The store opens for them automatically. Removing someone keeps all the sales they rang up.

## One login, several stores

A login can own or work in more than one store. The header shows the open store and role; **switch** opens the store list (and "create another store").

---

## Updating the app later

Edit the file and upload the new `index.html` (and `sw.js` if it changed) to the repo. Pages refreshes within a minute and installed apps update next time they're opened online.

**When an update changes the database**, run that update's migration file in the SQL Editor first, then upload the new HTML. Older app copies that are still open keep syncing their offline sales through `record_sale_v2` (works for any login in exactly one store) until they reload.

## Before charging customers

- Move the Supabase project to the **Pro plan**: free projects pause after a week of inactivity and have no daily backups — not acceptable for paying stores. On Pro, Part E (keep-alive) is no longer needed.
- Billing is not built yet. Each store has `plan` and `trial_ends_at` fields ready for it (new stores start a 30-day trial; your migrated store is `active`), but the app does not enforce them yet.

## Backups

The **Export CSV** button (managers/owners) still works for a store's own backup copies.

---

## Quick troubleshooting

- **404 on the live URL** — the file in your repo isn't named exactly `index.html`, or the URL's capitalization differs (GitHub Pages is case-sensitive).
- **"No connection" on the store screen** — the device can't reach Supabase. Fix the connection and tap *check for invites*. (A device that opened a store before can still sell offline.)
- **Staff member sees "Set up your store" instead of your store** — they signed up with a different email than the invite, or haven't confirmed it yet. Check **👥 Team → Invited**; re-invite the exact email they used.
- **Cashier can't see a button** — that's by design; Team, Suppliers, Restock, Reports, Dashboard, Import/Export and stock editing are for owners and managers.
- **"Sale failed: Not enough stock"** — the server refused to oversell (another till sold the last one). Offline sales are never refused for stock; they're flagged `needs_review` instead.
