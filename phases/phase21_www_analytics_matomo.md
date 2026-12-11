# Phase 21: Visitor analytics on vm-www-1 (.184) — Matomo

**Status:** ✅ LIVE Nov 27, 2026 (approved via AskQuestion: "Yes, go ahead and build"). Both apps ship the tracker:
Dionysus `05e84a4` (site 1), Capricorn `664e4c4` (site 2, its Phase 31). Prerequisite (Traefik access log) done
Nov 27 12:21 EST — `phase7` → DIONYSUS.

**Live check (Nov 27, 1:17 PM EST, measured by the AI after Andrew reported "both work"):** both PROD pages' HTML
references the tracker; Matomo DB: Dionysus 1 visit / 3 actions (12:58 EST), Capricorn 1 visit / 1 action (13:08 EST);
the hourly `core:archive` cron ran on its own at 13:05 (`done`). ✅ T2 for Dionysus (3 route changes = 3 actions in one
visit). 🔲 Still open: T2 for Capricorn (1 action seen — switch modules and expect more); T3 (ad blocker);
T4 from OUTSIDE (`https://<WAN IP>:8443` must time out — phone on cellular).

## ▶️ BUILD RESULTS (Nov 27, 2026, 12:28–12:36 EST)
- **Matomo 5.14.3** (`matomo:5-apache`) + **MariaDB 11.4.13** (`mariadb:11.4`) in `/opt/matomo` (compose project `matomo`,
  volumes `matomo_html`, `matomo_db`; DB on `matomo_internal` only). RAM: 165 MiB + 106 MiB.
  🔁 **Now Matomo 6.0.0, new volume layout** — see ⬆️ UPGRADE below (`matomo_html` is the 5.x rollback copy only).
  Passwords: `/opt/matomo/.env` (root 600) + `PASSWORDS.md` → "Matomo visitor analytics". Super user `andrew`.
- **Sites:** 1 = Dionysus (`https://dionysus.gothamtechnologies.com`), 2 = Capricorn (`https://cap.gothamtechnologies.com`),
  both America/New_York.
- **Traefik:** entrypoint `lan` `:8443` added (+ port `8443:8443`); recreated in 1.5 s, cap/www/dionysus 200 before/after.
  Every pre-existing router is pinned to `websecure` (measured) — so `lan` carries ONLY `matomo-ui`.
- **`184.fw`:** `IN ACCEPT -source 192.168.1.0/24 -p tcp -dport 8443` (backup `/root/184.fw.bak-20261127`); compiled, live.
- **Install:** wizard driven with `curl` from `.195` (the IDE browser refuses the self-signed cert). GeoIP: DB-IP City Lite
  (`misc/DBIP-City.mmdb`, 127 MB), provider `geoip2php`, updater monthly. `PrivacyManager.ipAnonymizerEnabled = 0` (full IPs).
  Global excluded IP `108.6.178.182`. `config.ini.php` [General]: `proxy_client_headers[] = HTTP_X_FORWARDED_FOR`,
  `proxy_ips[] = 172.18.0.0/16`, `assume_secure_protocol = 1`, `force_ssl = 1`, `enable_browser_archiving_triggering = 0`,
  `trusted_hosts[] = "192.168.1.184:8443"` (the image pre-sets proxy host/scheme headers; a duplicate line was removed).
- **Archiving:** `/etc/cron.d/matomo-archive` — hourly at :05, log `/var/log/matomo-archive.log`; first manual run exit 0.
  🔁 **Changed Nov 27, 2:11 PM (Andrew: "recalculate on open AND cron every 5 minutes")** — charts lagged the live
  Visitor Log by up to an hour. Now: cron `*/5`; browser-triggered archiving back ON (the `= 0` override was dropped —
  Matomo deletes a `config:set` that equals the global default `1`, so the line is simply absent);
  `time_before_today_archive_considered_outdated = 10` (today's numbers are rebuilt on view when > 10 s old).
  ✅ Proven: today's `VisitsSummary` archives for both sites stamped **14:11:46** = the moment of an API read, not the
  14:05 cron; report totals = raw `log_visit` (site 1: 3 visits / 9 actions; site 2: 1 / 1). First `*/5` run fired
  14:15:01, `done: 8 req, 4167 ms, no error`. Cost per full run ~4 s.
  Backups: `config/config.ini.php.bak-20261127` (in the container volume), `/root/matomo-archive.cron.bak-20261127`.
  ✅ `General.default_day = "today"` (Andrew, Nov 27 2:16 PM) — Matomo's default is `yesterday`, which hid today's visits
  from every chart. No per-user `defaultReportDate` preference overrides it (checked `matomo_option`).
- ⚠️ **UPDATES DID NOT ARRIVE BY PULLING THE IMAGE** (found Nov 27): volume `matomo_html` held the WHOLE code tree, and the
  image entrypoint copies code only `if [ ! -e matomo.php ]` — and the image declares `VOLUME /var/www/html`, so even an
  anonymous volume survives a plain recreate. A new tag (even a 5.x security patch) changed nothing. → FIXED below.

## ⬆️ UPGRADE 5.14.3 → 6.0.0 (Nov 27, 2026, 2:18–2:20 PM; Andrew: "Upgrade now")
- Why now: 6.0.0 released Nov 23 (5.x LTS = security fixes only, to Nov 23, 2027); requirements met (PHP 8.4 in image,
  MariaDB 11.4 ≥ 10.6); one day of data; nothing depends on Matomo (tracker is async — apps unaffected while it is down).
- **Backup first:** `/opt/matomo/backup-20261127-pre6/` (root 700): `matomo-db.sql.gz` (`mariadb-dump --single-transaction`,
  38 tables), the old `docker-compose.yml` (`5-apache` + `html` volume), `config.ini.php`.
- **NEW LAYOUT (image tag = version):** state = DB + two bind mounts, `./data/config` → `config/` and `./data/misc` → `misc/`
  (holds `DBIP-City.mmdb`); code = the image's anonymous volume. The entrypoint's tar extracts the new version's
  `global.ini.php` etc. over `data/config` and leaves `config.ini.php` (not in the tarball) alone.
- **`/opt/matomo/upgrade.sh`** = `compose pull matomo` → `up -d --renew-anon-volumes matomo` → `console core:update --yes`
  → `core:version`. ⛔ Never a plain `up -d` after changing the tag — without `-V` the old code volume is reattached.
- Ran in **20 s**: 17 migration steps, no errors — SEO plugin uninstalled, `TrackingSpamPrevention` activated,
  `log_visit.consent` added, `log_page_view_time` created, `datatable_archiving_maximum_rows_actions_flat = 0` set.
- ✅ Re-validated on 6.0.0: config (incl. `trusted_hosts` — the 6.0 proxy-hostname check did NOT trip), login, LAN 200 /
  non-LAN 403 / forged-XFF 403, `/s/a.js` 200 JS on both hosts, app fallback for `/matomo.php`, real WAN IP + forged XFF
  ignored + city/lat-long (test visit 7 deleted, exclusion restored), `core:archive` exit 0 (3.9 s).
- ⚠️ `data/config` dir mode went back to 755 (the tar extract); `config.ini.php` stays 640 www-data.
- **Rollback:** restore `backup-20261127-pre6/docker-compose.yml` (5-apache + the still-present `matomo_html` volume), load
  the dump, `up -d`. 🔲 Delete volume `matomo_html` + the backup dir once 6.0 has run clean for a while — ask first.

**Validation (measured):**
| Trap | Test | Result |
|---|---|---|
| T4 | `/index.php`, `/matomo.php`, `/s/index.php` on dionysus + cap | each app's own page — never Matomo ✅ |
| T4 | `:443` with `Host: 192.168.1.184` | Capricorn ✅ |
| T4 | `:8443` from a non-LAN source (inside `.184`), also with forged `X-Forwarded-For: 192.168.1.5` | 403 ✅ |
| T4 | `:8443` from `.195` | Matomo ✅ — 🔲 from OUTSIDE (`<WAN IP>:8443` must time out) not yet tested |
| T7 | `/s/a.js` on dionysus + cap | 200 `text/javascript` ✅ |
| T1 | hit via public name from `.195` (exclusion swapped to `192.0.2.1` for the test) | `visitIp` `108.6.178.182` (real WAN, not 172.18.x), correct home-area city + lat/long ✅ |
| T1 | same with forged `X-Forwarded-For: 1.2.3.4` | ignored — same real IP ✅ (Traefik drops client XFF) |
| — | exclusion with home IP in place | both hits dropped ✅ (negative shown before the positive) |
| T6 | `core:archive` manual run | exit 0 ✅ |
| T2, T3 | SPA route changes; ad blocker | 🔲 after the snippets ship |
Test visit deleted (`PrivacyManager.deleteDataSubjects`: 1 visit, 2 actions); exclusion restored to `108.6.178.182`.

⚠️ **Gotchas found:** `SitesManager.setGlobalExcludedIps` refuses an empty value — swap to a TEST-NET IP to test, then
restore. curl's default user agent may be counted as a bot — test with a browser UA. The install cookie jar + session
token (`working/matomo-install.*`) were deleted the same session.

## 🧩 SNIPPETS — as handed to the Dionysus and Capricorn projects (both SHIPPED Nov 27; their repos own the live code)
**Dionysus** (`frontend/index.html` `<head>`; site ID **1**). Gated on the PROD hostname so DEV/QA never send data:
```html
<script>
  if (location.hostname === 'dionysus.gothamtechnologies.com') {
    var _paq = (window._paq = window._paq || []);
    _paq.push(['enableLinkTracking']);
    _paq.push(['setTrackerUrl', '/s/a.php']);
    _paq.push(['setSiteId', '1']);
    var g = document.createElement('script');
    g.async = true; g.src = '/s/a.js';
    document.head.appendChild(g);
  }
</script>
```
…and ONE page view per route change (react-router v6, e.g. in `Layout.tsx`, which already has `useLocation`) — this
also covers the first page, so the head snippet must NOT call `trackPageView` itself (T2):
```tsx
useEffect(() => {
  const paq = (window as { _paq?: unknown[][] })._paq
  if (!paq) return
  paq.push(['setCustomUrl', window.location.href])
  paq.push(['setDocumentTitle', document.title])
  paq.push(['trackPageView'])
}, [location.pathname, location.search])
```
**Capricorn:** the same with hostname `cap.gothamtechnologies.com` and site ID **2**. It has NO URL routing (navigation is
`currentPath` state in `components/Layout.tsx`; the URL never changes), so it sends VIRTUAL page views:
`setCustomUrl('https://cap.gothamtechnologies.com/' + currentPath)` on each `currentPath` change.
Its record: `unified_ui_DEV_PROD_GCP/project/phases/phase31_matomo_analytics.md`.

**Andrew's decisions (Nov 27, AskQuestion):** (1) backups — **keep `.184` unbacked** (July decision stands, now
knowingly covering Matomo history + Dionysus SQLite); (2) **full IPs**, no anonymisation; (3) **exclude the home WAN IP**
`108.6.178.182` (accepts hiding friends on his Wi-Fi; the WAN IP is dynamic — re-check if it changes);
(4) track **Dionysus AND Capricorn** (Capricorn's snippet is its own project's change); (5) git path — not answered,
proposal stands.
**Depends on:** Phase 7 (vm-www-1, Traefik), Phase 12 (`.184` DMZ firewall).

---

## 1. Goal (Andrew, Nov 27)
A web dashboard **only Andrew can reach** showing who uses the apps on `.184` — first of all how often his
friends use Dionysus (live since Nov 27). Wanted: history of connections, **a map** of where they come from,
**rich per-person and per-session detail**.

**Choice made (AskQuestion, Nov 27):** Matomo, over Grafana+Loki, GoAccess and Umami — the only one with a
per-visitor profile (every visit, every page, device, location) that follows a friend across IP changes.
Traefik's access log stays as the raw, app-independent record underneath.

## 2. What Matomo will show
Visitor log (each visit: IP, city/region/country, ISP, device type/model, OS, browser, screen, language, referrer,
duration, the pages in order) · **visitor profile** (all visits of one person, first/last seen, visit count) ·
**Visitor Map + Real-time Map** (core plugin `UserCountryMap`) · visits per day/week, returning vs new, top pages.
GeoIP = DB-IP City Lite, auto-downloaded monthly by Matomo (`.184` has internet egress; LAN egress is dropped).
Not included: heatmaps / session recordings (paid plugins).

## 3. Design

```
friend's browser ──https──► Traefik (.184:443)
   │  GET  /s/a.js  ┐   router `dionysus-stats` (Host dionysus… && Path /s/a.js | /s/a.php)
   │  POST /s/a.php ┘   middleware replacePathRegex → /matomo.js | /matomo.php ──► matomo:80 (web net)
   └─ everything else ─► router `dionysus` (unchanged) ──► dionysus-frontend-prod

any LAN PC (192.168.1.x) ──https──► .184:8443 ──► Traefik entrypoint `lan` (NOT forwarded by the router)
   router `matomo-ui` (entrypoint lan ONLY, ipAllowList 192.168.1.0/24) ──► matomo:80 (UI, login)
```

- **Location:** `/opt/matomo/` (beside `/opt/traefik`, `/opt/splash`) — compose project `matomo`, owned by THIS repo
  (it is ingress observability = infra, not an app). Images pinned: `matomo:5-apache`, `mariadb:11.4` (LTS).
- **Networks:** `matomo` joins `web` (Traefik must reach the tracker) + its own `matomo_internal` with MariaDB.
  MariaDB is on `matomo_internal` ONLY.
- **"Only Andrew" = LAN-only UI at `https://192.168.1.184:8443`** (Andrew, Nov 27: "open it from computers on my
  192.168.1/xx network like capricorn"; replaces the first draft's SSH tunnel). Four layers:
  1. the router forwards only 80/443 to `.184` — 8443 has no path from the internet;
  2. `184.fw` gains `IN ACCEPT -source 192.168.1.0/24 -p tcp -dport 8443` (the Phase 12 DMZ is about `.184` NOT
     reaching INTO the LAN — the OUT rules are untouched, and the LAN already reaches `.184` on 80/443);
  3. a NEW Traefik entrypoint `lan` (:8443) carries ONLY the `matomo-ui` router, with an `ipAllowList` of
     `192.168.1.0/24` — the public `websecure` entrypoint never routes the UI, so a router mistake cannot expose it;
  4. the Matomo login.
  TLS = Traefik's default self-signed cert (browser warning once, same as `https://192.168.1.184` for Capricorn —
  Let's Encrypt cannot issue for a LAN-only name without DNS-01/Route53 credentials, which Phase 7 chose not to hold).
  Only two exact paths on Dionysus's public host are internet-facing: the tracker script and the tracking endpoint.
  ⚠️ Any LAN device reaches the login page (household devices too). Tailnet clients probably do as well — the
  host's subnet router SNATs to `.150`, inside the /24 — UNVERIFIED.
  Rejected: Matomo port 8090 straight on the LAN (login over plain HTTP); a `/matomo` path on `Host(192.168.1.184)`
  (Capricorn owns that router; Matomo is poor under a sub-path).
- **Same-origin tracker paths** (`/s/a.js`, `/s/a.php` on `dionysus.gothamtechnologies.com`): no third-party
  host, no extra DNS name or certificate, and file names that ad-block lists do not match on.
- **Real visitor IP into Matomo:** Traefik strips client-sent `X-Forwarded-For` and sets its own (entrypoint not
  configured to trust forwarded headers), so Matomo trusts `HTTP_X_FORWARDED_FOR` only from the `web` subnet:
  `proxy_client_headers[] = HTTP_X_FORWARDED_FOR`, `proxy_ips[] = <web subnet CIDR, measured at build>`.
- **Archiving:** browser-triggered archiving OFF; host cron hourly `docker exec matomo php console core:archive`.
- **Dionysus side (NOT this repo — Dionysus project change):** a tracker snippet in the SPA that loads `/s/a.js`,
  posts to `/s/a.php`, and calls `trackPageView` on EVERY route change (React router), not just page load.
  This repo supplies the snippet + site ID; the Dionysus repo commits and deploys it.
- **Backfill (optional):** Matomo's `import_logs.py` could replay the Traefik log from Nov 27 12:21 onward. Traefik
  JSON is not one of its built-in formats — needs a custom regex or conversion; skip unless Andrew wants those hours.

## 4. Decisions for Andrew
1. **Backups.** `.184` is deliberately UNBACKED (July 9 WON'T-FIX: "WWW = vanity, rebuildable"). Matomo's history is
   not rebuildable — and neither, now, is Dionysus's SQLite volume. `.184` cannot reach the NAS (DMZ), so in-guest
   dumps have nowhere to go. Options: (a) add 184 to `critical-nightly` (vzdump from the host → NAS; reverses July);
   (b) accept the loss. ⛔ Not changed without Andrew.
2. **IP anonymisation:** OFF (full IPs — "rich info on the person") vs Matomo's 2-byte default. Plan assumes OFF.
3. **Excluding Andrew:** exclude the home WAN IP `108.6.178.182` (also hides friends using Andrew's Wi-Fi) or use
   Matomo's opt-out cookie on Andrew's own browsers. Plan assumes the cookie.
4. **Capricorn / splash too?** Capricorn is not ours to change (needs its own project's snippet). Default: Dionysus
   only; the Traefik access log already covers all three hosts.
5. **Where the compose lives in git:** proposed `services/vm-www-1/matomo/` (compose +
   `config.ini.php` template); passwords in a gitignored `.env` + `PASSWORDS.md`.

## 5. Traps declared up front (each gets a test in §7)
- **T1** Every visit shows Traefik's IP (`172.18.x`) — proxy headers not trusted. Silent: reports still fill up.
- **T2** Only the first page of each visit is counted — SPA route changes not tracked.
- **T3** Ad blockers drop the tracker — under-counting that looks like "nobody uses it".
- **T4** The UI leaks through Traefik (a label, a catch-all router, or `Host(192.168.1.184)` — Capricorn's).
- **T5** `trusted_hosts` mismatch: UI at `192.168.1.184:8443` refuses to load or redirects to the wrong host/port.
- **T6** Archiving not running: Visitor Log has data, every report says "no data".
- **T7** Router priority: Dionysus's catch-all `Host()` router beats the stats router and `/s/a.js` returns the SPA.
- **T8** A Dionysus redeploy touches Matomo, or a Matomo change touches Capricorn/Dionysus (Traefik restart).

## 6. Tasks
1. Measure: Docker Hub reachable from `.184`; `web` subnet CIDR; free RAM/disk (Nov 27: 5.6 GiB avail, 18 GB free).
2. Write `/opt/matomo/docker-compose.yml` + `.env` (DB passwords → `PASSWORDS.md`); `docker compose up -d`.
3. LAN access: Traefik `entryPoints.lan` (:8443) in `/opt/traefik/traefik.yml` + port `8443:8443` in its compose
   (backup first; ~2 s Traefik restart, all three sites checked before/after); `184.fw` rule for 8443 from the /24.
4. Install wizard at `https://192.168.1.184:8443`; super-user to `PASSWORDS.md`; site "Dionysus" (site ID recorded).
5. `config.ini.php`: `trusted_hosts` (`192.168.1.184:8443`), `proxy_client_headers`, `proxy_ips`, `assume_secure_protocol`;
   browser archiving off; GeoIP provider DB-IP + auto-update; anonymisation per decision 2.
6. Traefik labels on `matomo`: the two tracker paths on `websecure` (+ `replacePathRegex`, explicit priority) and the
   `matomo-ui` router on `lan` ONLY (+ `ipAllowList`).
7. Host cron for `core:archive` (hourly) — `/etc/cron.d/matomo-archive`.
8. Hand the snippet to the Dionysus project; it deploys via its own pipeline.
9. Docs: `phase7` DIONYSUS/Matomo facts, `MEMORY.md` §4 `.184` row, `INDEX.md` row → ✅, `reference/` if a recipe emerges.

## 7. Validation (each from the place the user stands, not from inside the box)
- T4: from OUTSIDE the LAN (phone on cellular): `https://dionysus…/index.php`, `/s/`, `https://cap…/index.php` and
  `https://<WAN IP>/` never show Matomo; `https://<WAN IP>:8443` times out. From a LAN PC other than `.195`:
  `https://192.168.1.184:8443` shows the login. From inside `.184` with a non-LAN source faked via `X-Forwarded-For`:
  still refused (ipAllowList must use the socket IP, not the header).
- T1: phone on cellular visits Dionysus → Visitor Log shows the carrier's public IP and a plausible city, not 172.18.x.
- T2: click through 3 routes → one visit with 3 actions.
- T3: repeat with uBlock Origin (default lists) in a desktop browser → still tracked.
- T6: after the hourly cron, Visits Overview shows the test visits.
- T7: `curl -sI https://dionysus…/s/a.js` → `Content-Type: application/javascript`, not `text/html`.
- T8: cap/www/dionysus 200 before and after every step; Matomo still up after a Dionysus redeploy.
- Rollback of the LAN path is one firewall line + one entrypoint, and is written down.

## 8. Rollback
`docker compose -f /opt/matomo/docker-compose.yml down` removes the tracker routes with the container (labels live on it);
Dionysus keeps working if the snippet's script fails to load (async). LAN path: delete the 8443 line from `184.fw`,
restore `/opt/traefik/*.bak-<date>` and `docker compose up -d --pull never` in `/opt/traefik`.

---

## DEMOTED VERBATIM FROM `phases/current_phase.md` — Dec 11, 2026 (`MAKE_MEMORIES` pass 18)

Nov 27 session handoff (Dionysus on .184, Traefik access log, Phase 21 Matomo build + 6.0 upgrade, .184 memory check). Demoted at the start of the Dec 11 session (Phase 22). Its live rules were already in MEMORY.md §3/§5; its open items are carried in RESUME HERE and in this file.

## 📘 SESSION Nov 27, 2026 — Dionysus documented on `.184`; Traefik access log; Matomo (Phase 21) built, live, now 6.0

🙋 *"Check .184 … add a web-based log and analytics dashboard only I can access … map … rich info on the person and
session … see how often my friends use Dionysus"* + *"update docs on this project to know it's now there"*. **Not a
Phase 18 session** — RESUME HERE's Phase 18 next step is unchanged.

### ✅ Done
1. **Startup (Nov 24 boot, carried):** clean tree, `origin` 0/0, GitLab snapshot stamped `main @ 198cbcc`; pools 3/9/4 %, ONLINE.
2. **`.184` audited (read-only)** → `phase7` 🍷 DIONYSUS section: two containers, compose in `~agamache/dionysus` (NOT `/opt`),
   frontend on `web` + `dionysus-prod_internal`, push deploy from `.182`, LE cert Nov 27, CNAME since Nov 16. Found: **no Traefik
   access log ever** (DEBUG to unrotated `json-file`); `184.fw` **stricter than `phase7`'s Jan table** (`phase12` is the truth);
   `.184` has **no backup job** (July WON'T-FIX). `MEMORY.md` §4/§6 + `INDEX` + `vm_standard.md` updated.
3. **Traefik access log ON** (Andrew: "now") — JSON `/var/log/traefik/access.log`, headers dropped except UA/Referer/XFF, INFO
   level, container log rotation, `logrotate` 400 days. Back in 2.2 s; three sites 200 before/after. Real `ClientHost` proven.
4. **Phase 21 planned → approved → built** (AskQuestion: Matomo; then *"open it from computers on my 192.168.1/xx network like
   capricorn"* → SSH-tunnel design replaced by Traefik entrypoint `lan` :8443 + `184.fw` LAN rule + `ipAllowList`). Decisions: keep
   `.184` unbacked, full IPs, exclude home WAN IP, track Dionysus + Capricorn. Installed by `curl` (IDE browser rejects the
   self-signed cert). Real-IP + forged-XFF + exposure tests all passed (`phase21` ▶️ BUILD RESULTS).
5. **Snippets handed to the two app projects as prompts** (Andrew pasted them): Dionysus `05e84a4` (route-change page views),
   Capricorn `664e4c4` (no URL routing → virtual page views on `currentPath`). **Measured live 1:17 PM:** both pages load the
   tracker; Dionysus 1 visit/3 actions, Capricorn 1/1; hourly archive ran on its own.
6. `MAKE_MEMORIES` pass 17: 17a demoted the Nov 22–24 handoff → `phase2` (`292b9e8`); committed `f056283`, pushed both.
7. **Charts near-real-time** (Andrew: *"recalculate on open AND cron every 5 minutes"*): cron `*/5`, browser-triggered
   archiving back on, today's archive TTL 10 s, `default_day = "today"`. Proven: today's archive stamped at the moment of an
   API read (14:11:46), not the cron; first `*/5` run 14:15.
8. **Matomo 5.14.3 → 6.0.0** (Andrew: *"Upgrade now"*) — backup → new layout (code = image, state = `data/config` +
   `data/misc` bind mounts + DB) → `/opt/matomo/upgrade.sh` (20 s, 17 migrations, clean) → every Phase 21 check re-run green.
9. **"184 at 90 % memory"** (Andrew wanted +4 GB and a reboot): measured — PVE counts guest page cache; `MemAvailable` 72 %,
   PSI 0, no OOM ever. No change made; Andrew asked only to confirm (`phase7` → 🧠).

### 🚨 Found
- **Every pre-existing Traefik router on `.184` is pinned to `websecure`** — that is what keeps `lan` :8443 Matomo-only. An app
  router WITHOUT an `entrypoints` label would attach to `lan` too, and `Host(192.168.1.184)` (Capricorn) would outrank
  Matomo's `PathPrefix(/)` on rule length — promoted to `MEMORY.md` §3.
- `SitesManager.setGlobalExcludedIps` refuses an empty value — swap to a TEST-NET IP to test, then restore.
- Capricorn's docs (`unified_ui_DEV_PROD_GCP/project/`) are OUTSIDE its git repo (`capricorn/`) — its Phase 31 record is untracked.
- 🚨 **The Matomo install could not receive ANY update by pulling an image** — whole code tree in a volume, entrypoint copies
  only into an empty `/var/www/html`, and the image's `VOLUME` keeps even an anonymous copy across recreates. Fixed by the
  6.0 layout; promoted to `MEMORY.md` §3 ("upgrades ONLY via `upgrade.sh`").
- ⭐ **PVE's VM memory % = total − free, cache included** — a "90 %" box had 72 % available. Same house rule as the GUI's 71 %
  vs 6 % on the pools: the layer that reports is not the layer that decides. Example added to `MEMORY.md` §5.

### 🔲 Open — for Andrew
- The three Phase 21 checks (RESUME HERE → Carried). Git path for the Matomo compose (`services/vm-www-1/matomo/`) — unanswered;
  the live files are only on `.184` (`/opt/matomo`) and `.184` is unbacked — a rebuild needs `phase21` + `PASSWORDS.md`.
- 💡 The WAN IP is dynamic: if Verizon changes it, Andrew's own visits start counting — update the exclusion.
- 🔲 Later: delete the 5.x rollback (`matomo_html` volume + `/opt/matomo/backup-20261127-pre6/`) — ask first.

