# Phase 22: Prometheus + Grafana monitoring and alerting for the whole lab

**Created:** December 11, 2026 — 4:30 PM EST · **Status:** ✅ **BUILT Dec 11, 2026 (15:58–17:05 EST)** — alerting integrated, NOT enabled (by direction)
**Scope:** INFRASTRUCTURE layer (CURSOR_RULES → PROJECT SCOPE). We watch hosts, VMs, containers, and endpoints. Capricorn and
Dionysus *internals* (DB schema, app metrics code) stay in their own projects; we only probe them from outside.
**Raw audit:** `inventory_raw/pve_audit_2026.12/` (Dec 11, 15:35–15:50 EST, read-only; names/images/ports only, no secrets).

🙋 *"Get standard and best-practices monitoring and alerting set up from community software and dashboard templates …
the PVE host itself, VMs (linux) and services running in containers … integrate email and text (telegram?) alerts but
don't configure or enable them yet."*

---

## ▶️ BUILD RESULTS (Dec 11, 2026) — read this first

**Start here: http://monitor.gothamtechnologies.com** (Route53 A → `192.168.1.188`, created by Andrew Dec 11) — landing page
(`portal` nginx in the stack, `stack/portal/`): one button per UI incl. Rancher `.187` + a lab-consoles row, each with a live
green/red dot read from Prometheus through nginx's GET-only `/api/v1/query` proxy (POST 403, other API paths 404 — tested).
⚠️ **F16 — the home router's DNS (`192.168.1.1`) returns NOTHING for public names that point at private IPs** (rebind
protection): `monitor.` and `rancher.` resolve via 8.8.8.8 but not via the router; public names (e.g. `dionysus.`) resolve fine.
Lab VMs use 8.8.8.8 so they are unaffected; **a Mac on house Wi-Fi uses the router** → allowlist `gothamtechnologies.com` in
the router's rebind setting, or give the Mac DNS 1.1.1.1/8.8.8.8, or `/etc/hosts`. `http://192.168.1.188/` always works.

**Where:** VM 188 `vm-monitoring-1` `192.168.1.188` (6 vCPU / 16 GB / 150 GB, `vm-critical`, `onboot 1` order 2, not backed up).
Grafana **http://192.168.1.188:3000** (home = *Lab Overview*; admin pw in `PASSWORDS.md`) · Prometheus **:9091** (Cockpit owns 9090) ·
Alertmanager **:9093** · OpenSearch Dashboards **:5601** · OpenSearch API **:9200** (auth always). LAN / tailnet only.

**Code (all in git, deploy is one command):** `proxmox/build-scripts/monitoring/` — `1-provision-vm.sh`, **`2-deploy-stack.sh`**
(rsync `stack/` → `/opt/monitoring`, then promtool config check + **rule unit tests** + amtool + compose, then up + reload;
`--check` = staging only), `4-setup-logpull-184.sh`, `fetch-dashboards.py` (pinned grafana.com revisions + our tailoring),
`pve-host/` (host exporters + `host.fw`), `stack/opensearch/bootstrap.sh` (security + template + ISM). Agents:
`www/ubuntu/setup_node_exporter.sh`, `setup_cadvisor.sh`, `setup_fluentbit.sh` (each `--check`; **second run = 0 changes, proven on every host**).

| What | Versions (pinned) | Coverage |
|---|---|---|
| Prometheus / Alertmanager / Grafana | 3.17.0 / 0.35.1 / 13.4.0 | 30 d, `retention.size 40GB` |
| node_exporter 1.13.1 | systemd binary | `.150 .180 .182 .183 .184 .185 .188 .191–.193 .195`; `.181` = GitLab's bundled one (rebound); `.187` = Rancher's (:9796) |
| cAdvisor 0.61.1 | container :8081 | the 10 Docker hosts (not `.181`, no containers) |
| pve-exporter 3.12.0 | token `pveexporter@pve!prometheus` (PVEAuditor) | all 17 guests + storages incl. NAS |
| blackbox 0.30.0 | 27 probes incl. the portal (all succeeding 17:50; 75/75 scrape targets up) | public sites via the real WAN hairpin, LAN services, CKA VIP `/readyz`, `.186` TCP, OpenSearch |
| smartctl_exporter 0.15.0 + zpool textfile | `.150` | 6 NVMe (wear/temp/errors), pool CAP/health |
| GitLab exporters | `gitlab.rb` rebind | node, redis, postgres, gitlab-exporter, workhorse, rails `/-/metrics` (per-table DB stats + per-endpoint SLIs **dropped**: ~50k → 6.8k series) |
| Traefik `/metrics` | `.184` internal :8080 | per router/service/code |
| OpenSearch 3.10.1 + Dashboards 3.10.0 + Fluent Bit 5.2.1 | ISM `logs-30d` | journald + Docker on 10 push hosts; `.184` journald + PROD containers + **Traefik access log via PULL** |

**Logins (Dec 11, Andrew's choice):** Grafana, OpenSearch/Dashboards and Rancher all `admin` / the shared password in
`PASSWORDS.md`. Grafana via `grafana cli admin reset-admin-password`; OpenSearch `admin` (reserved — API refuses) via
`securityadmin` backup → edit hash → upload, live value in `secrets/opensearch_admin_password` (`bootstrap.sh`/`measure.sh` read
it; `opensearch.env` KEEPS the strong initial value — the first-start installer rejects weak ones); Rancher via the v3
`changepassword` API after lowering setting `password-min-length` 12 → 8. Every new login 200 and every old one 401 — tested.
Service users `kibanaserver`/`fluentbit`/`grafana` unchanged and still 200.
**Alerts — investigate** (ours, `/d/lab-alerts`, opened from the Lab Overview alert tiles): firing table whose cells link to that host's logs from 1 h before it fired / Node Exporter Full / the rule; rule summaries (expand a row); disk/CPU/mem context and logs for only the alerting hosts; alert history timeline.
**Dashboards (9 = Alerts above + Logs + these 7):** Lab Overview (ours), Node Exporter Full 1860 r46, Proxmox 10347 r5, cAdvisor 19792 r6, Traefik 17346 r9,
Blackbox 13659 r1, Alertmanager 9578 r4, **Logs (OpenSearch)** (ours: volume by host, errors by host, search, PROD HTTP status).
✅ Every panel opened and read in the browser: empty panels were either **removed** (LXC disk — no LXC; CFS throttling — no CPU
limits anywhere) or **labelled** "none in window" (5xx/other codes/request size; notifications — receivers are `null`).

**Alerting:** 41 rules in 6 files (`stack/prometheus/rules/`), unit-tested on every deploy (`tests/rules_test.yml`: F1 replay,
F2 disk, ZFS 85 %). Receivers `email-gmail` + `telegram` + `email-and-telegram` **defined; every route → `null`** (enable = the
commented block at the top of `alertmanager.yml`; secrets are placeholder files under `/opt/monitoring/secrets/alertmanager/`).
**Live positive controls:** `HostDiskSpaceLow` **fired for real on `.183`** (9.0 % free — F2); `HostDown` drill — stopped
node_exporter on `.182` 16:22:41 → warning **firing** at 16:28 in Prometheus AND Alertmanager (receiver `null`) → started 16:29:14
→ resolved < 75 s. Unit tests replay F1 (prod endpoint → critical at 2 min).

**Measured 17:01 (t+57 min):** **69.3k active series, 1,961 samples/s**, Prometheus RSS 0.3 GB · OpenSearch 4.4k docs / 1.9 MB ·
VM 8.9 of 15.6 GiB available, root 6 %. Projection: ~0.25–0.55 GB/day metrics (**8–16 GB / 30 d**, cap 40 GB), logs ~1–2 GB / 30 d.
Agent cost on a 2-vCPU Swarm node: node_exporter 23 MB, cAdvisor 83 MB, Fluent Bit 7.5 MB, each < 0.3 % CPU.
⚠️ The +24 h re-measure (transient `systemd-run` timer) left no output file and no run in the journal; why was not traced.
✅ **Measured Dec 31 instead (t+20 days, better than +24 h):** **95.2k active series, 2,062 samples/s**, Prometheus RSS 0.42 GB, blocks
4.7 GB = **~0.24 GB/day** (~7 GB / 30 d; the low end of the projection). OpenSearch 1.8 GB in all, ~105 MB on a normal day (~9.5 GB / 90 d).
Host: root 11 % (129 G free), 9.1 of 15.6 GiB RAM available (just after a reboot).

**Changes outside `.188` (each reversible, each verified):**
- `.150`: user/token `pveexporter@pve`; node_exporter + smartctl_exporter + `zpool-textfile.timer`; **new `host.fw`** (`.188` → 9100/9633).
  Proven: new SSH + `:8006` from `.195` OK, `:9100` from `.195` blocked. Rollback: `rm /etc/pve/nodes/pve/host.fw; pve-firewall restart`.
- `.181`: `gitlab.rb` Phase 22 block (backup `gitlab.rb.bak-20261211-p22`) + reconfigure (104 s, 26 resources); **new `181.fw`**
  (`policy_in ACCEPT`, exporter ports `.188` only). Web/SSH/registry from `.195` + runner unchanged.
- `.184`: `184.fw` two inbound rules (see `phase12` note); agents by scp; **Traefik `metrics:` block** (backup
  `traefik.yml.bak-20261211-p22`; dry-run parsed first; restart → first 200 in **6.35 s**); Fluent Bit `--mode export --network none`;
  user `logpull` (no password, `restrict,command="rrsync -ro /var/log/lab-export/"` — shell and write both **refused**, tested).
  **`.184 → LAN` re-tested BLOCKED** after every change.
- All agent hosts: node_exporter (systemd), cAdvisor + Fluent Bit (containers, `restart=always`), `/etc/fluent-bit-lab/` (0600 pw).

**Findings during the build (beyond F1–F7):**
- **F8** GitLab's exporters are ~50k series raw — 80 % per-table DB stats; dropped at scrape (they are GitLab's internals, not infra).
- **F9** cAdvisor reports no per-container filesystem usage on either storage driver — host disk alerts come from node_exporter.
- ✅ **F10 DONE Dec 31, 2026: v3.8.3, pinned (`phase7`).** Was: `.184` runs `traefik:latest` = **3.6.7 (Jan 2026)**; upstream is 3.8.x. A `docker compose pull`/recreate would jump two minors
  unplanned — pin it (Capricorn-side compose? no: Traefik is infra — but ask before changing).
- **F11** `rsync --delete` removed a dir that Docker had auto-created for a not-yet-existing bind mount → Grafana held a deleted
  inode ("no such file"); fixed by restart. ⭐ Create bind-mount source dirs in the repo before first `compose up`.
- **F12** `gitlab-runner list` printed the runner's `glrt-` token into the session transcript (no file) — rotate if wanted.
- **F13** OpenSearch demo security ships users with public passwords (`kibanaro/kibanaro`, `logstash/logstash`, …) and
  `kibanaserver/kibanaserver` (reserved: API can't change it) — deleted / rotated by `bootstrap.sh`; `kibanaserver/kibanaserver` now **401**.
- **F14** First `logs_writer` role used `crud` = **read too** (the shipper key on every host could read every host's logs) → `write` only; proven 403.
- **F15** Our own blackbox probes hit the three public sites every 30 s (~8.6k Traefik log lines/day/site). Matomo unaffected (no JS).

🔲 **Open items (Andrew):**
1. **Enable alerting**: put the Gmail app password (`PASSWORDS.md` → Gmail SMTP Relay) in `secrets/alertmanager/smtp_password`,
   create a Telegram bot (@BotFather) → token + chat id files, swap the routes block, `2-deploy-stack.sh`.
2. **Dead-man switch** off the Z6 (healthchecks.io or a checker on `.195`) for the `Watchdog` alert.
3. **F1 root cause** (unless-stopped Traefik not restarted) still unknown; consider `restart: always` for Traefik + a post-reboot
   service check in `refresh.sh` (it reports DONE on uptime alone). **F10** pin Traefik. **F2** SonarQube disk (9 %, still falling).
4. Logs not yet shipped from **`.150`** (no Docker; would need a third-party apt repo on the hypervisor) and **`.187`** (k3s — DaemonSet
   or host package). Decide. NAS SNMP (DSM) for disk health/temps — later.
5. GitLab: disable the bundled Prometheus (saves ~480 MB + 4.5 GB) once ours has run a while; Gitaly exporter skipped (config-hash merge risk).
6. Prometheus is on the latest line (Q9) → ~6-week minor cadence: upgrade = bump tag in `compose.yaml` + `2-deploy-stack.sh`.

---

## 📊 OPENSEARCH DASHBOARDS (Dec 11, 2026, 18:35–19:00) — 12 log dashboards

🙋 *"Create dashboards for all logical things … PVE, VMs, clusters, each application … click anything I want to investigate and
search for log levels or specific strings."* Decisions (AskQuestion): PVE logs via the vendor `.deb` (pinned + held); **no k8s logs**
(CKA + `.186` stay agentless; `.187` not wired) → no Kubernetes dashboard; GitLab app logs (warn+ / failures only); level detection on.

**Where:** http://192.168.1.188:5601 → lands on **Lab Logs — Overview** (`defaultRoute`); portal button links there too. Code:
`stack/opensearch/dashboards.py` (fixed ids, `_bulk_create?overwrite=true` — ⛔ **edit the script, not the UI**; a re-run
overwrites UI edits). Dashboards: Overview · Hosts & VMs (journald: failed units, SSH, kernel/OOM) · PVE host · Docker Swarm ·
Capricorn · Dionysus · PROD edge (Traefik: status, routers, client IPs, paths, slowest, 4xx/5xx, > 1 s) · Matomo · GitLab + runner ·
SonarQube · Jenkins · Monitoring. Same frame on each: nav bar to all 12, dropdowns (host, environment=`role`, source, container,
unit, level), counts (lines / errors / warnings), volume by level, share by level; then its own panels; then saved searches.
Clicking any slice / bar / row filters the page; search bar = DQL (`level:err`, `message:timeout`, `container:capricorn* and level:(err or warning)`).
✅ All 12 opened in the browser: **0 panel errors**; the only empty panels were honest (no errors in Capricorn/Dionysus/Matomo in 24 h;
`jenkins.service` wrote nothing to the journal today — `journalctl -u jenkins` agrees).

**Changes it needed:**
- **Fluent Bit `lab.lua`:** `level` for EVERY source (journald PRIORITY; container text: JSON/logfmt `level=` / first standalone
  `ERROR|WARN|INFO…` word; Traefik 5xx=err 4xx=warning; GitLab JSON `severity`/`level`) → one level filter works everywhere.
  Unit-tested with 10 dummy records (incl. the trap `INFO: no errors found` → info; Sidekiq INFO + Rails 200 dropped).
  Index families kept to 4 (`logs-journal|docker|traefik|app-*`): 1 shard/day × 90 d on ONE node vs the 1000-shard default.
- **GitLab app logs** on `.181` (`--tail` ×7 → `logs-app-*`): Rails only 4xx/5xx or > 2 s, exceptions, Sidekiq/Gitaly/Workhorse
  only warning+, registry (svlogd-prefixed JSON parsed), nginx errors. (Full INFO would be ~120 MB/day — more than the rest of the lab.)
- **PVE host logs:** `setup_fluentbit.sh --native` — vendor `fluent-bit` 5.2.1 from packages.fluentbit.io (trixie), `apt-mark hold`,
  systemd drop-in, same config with host paths, no Docker input; `host.fw` + `.188 → 2020`; Prometheus job `fluentbit` now 11/11.
- **OSD tenants:** objects live in the Global tenant; the browser landed in admin's Private tenant ("create an index pattern").
  The image only maps a fixed env list, so `stack/opensearch-dashboards/config/` (directory mount) now sets
  `tenants.enable_private: false`, `preferred: [Global]`.
- **D1 `.184` journal noise: 7,993 lines/h** — ~100 per 60-s log pull (systemd started + stopped `user@995` for `logpull` each time).
  `loginctl enable-linger logpull` → ~1,480/h in the first 5 min and falling (in `4-setup-logpull-184.sh`).
- **D2 `ProdContainerGone` false alarm** on the recreated `.184` fluent-bit: the rule kept per-container-ID series, so the OLD id
  looked "gone" (would fire on every PROD deploy). Now `max by (instance, name, role)`; unit test added (recreated = silent,
  removed = fires). The test gate caught my own wrong expected string first — nothing deployed until it passed.
- Deploy-time `promtool`/`amtool` containers are named `p22-validate-*` and dropped by `lab.lua` (were random names in logs).

---

## 🧹 RETENTION (Dec 11, 2026, 17:55–18:30) — audit → 7 decisions → built

🙋 *"SonarQube is a problem … audit everything and tell me where we can add retention rules and pruning jobs … 90 days of logs
and 30 days of images is enough."* Raw audit: `inventory_raw/pve_audit_2026.12/2[0-8]_*`.

**Correction first (F2 revisited):** `.183` was **not growing**. Free space was flat 16:09–16:39 (2,711 MB), dropped once by 177 MB at
16:52 (= the Fluent Bit image pull), flat since. `HostDiskWillFillIn24h` (6 h window, 30 m `for`) extrapolated that one step; it is now
24 h + 2 h `for`. SonarQube's own data is ~370 MB; the 30 G disk was full of OS waste. ⛔ A trend alert must not see a step as a trend.

**What the audit found — NOTHING pruned anything, anywhere:**

| Store | Size found | Cause | Rule now |
|---|---|---|---|
| apt `.deb` cache | 10.4 G `.181`, 7.5 G `.182`, ~4.2 G `.180/.183/.184`, 2 G `.185`, 1 G `.150` | masked apt timers also killed autoclean; `refresh.sh` never cleaned | `refresh.sh` + weekly prune: `apt-get clean` |
| Docker images unused | 8 G runner (771 MB Capricorn backends per deploy), 10.4 G `.195`, 3.6 G `.184` | no prune job | weekly: unused images **created > 30 d** removed |
| Docker build cache | 23 G `.195`, 4 G runner | no prune | weekly: > 30 d |
| Runner cache volumes | 2.8 G, 16 volumes | runner never removes them | weekly `clear-docker-cache prune-volumes` (runner-labelled only — read the script) |
| Snaps | 5 G × 5 VMs, 22 revisions incl. desktop snaps on servers | early desktop-mode build | `refresh.retain=2` + disabled revisions removed weekly (desktop snaps KEPT — Andrew) |
| journald | ~700 MB, no limit | none set | `MaxRetentionSec=90day`, `SystemMaxUse=1G` |
| Container json logs | ≤150 MB, unbounded (F5) | no `log-opts` | `daemon.json` json-file 50m × 5 — **merged + `dockerd --validate`d, applies at next dockerd restart** (never restart dockerd ad hoc: F1) |
| GitLab registry | 158 tags × Capricorn fe/be, 128 pg; 2.6 G blobs | no cleanup policy | policy on 5 projects: > 30 d deleted, keep `latest` + 10 newest, daily; **monthly `registry-garbage-collect -m`** (first Sun 05:00; stops the registry while running) |
| GitLab bundled Prometheus | 4.4 G | duplicated by `.188` | **disabled** (+ bundled Alertmanager) and data removed; exporters still scraped (7/7 up) |
| GitLab backups | 83 MB, `backup_keep_time` unset (= forever) | package-upgrade auto-backups | `backup_keep_time` 30 d |
| OpenSearch | ISM 30 d | Q2 | **90 d** (`logs-90d`; the 3 existing indices moved) |
| Traefik access log `.184` | logrotate 400 d | Nov 27 choice | **kept 400 d** (Andrew) |
| vzdump | keep-last=7 both jobs (GitLab 170 G, critical 141 G on NAS) | — | unchanged |
| ZFS snapshots | 34, 5.2 G | deliberate reset points (`c01–c03`, `.186` stages, pre-upgrade) | **never auto-pruned** |
| CI artifacts | default expiry 30 d already | — | unchanged |
| k8s nodes `.186/.187/.201–.205` | kubelet image GC | — | untouched (script refuses `.186`/CKA) |

**Built:** `www/ubuntu/setup_retention.sh` (profiles `standard`/`prod`/`runner`/`workstation`; `prod` keeps dangling images until
30 d old for rollback) on all 11 Docker hosts → `lab-prune.timer` Sun ~04:30 + metric `lab_prune_last_success_timestamp_seconds`
(rule `LabPruneStale` > 9 d; `.181` writes into GitLab's own textfile dir) · `proxmox/build-scripts/monitoring/gitlab-retention.sh`
(reconfigure 109 s) · OpenSearch `bootstrap.sh` step 5 (90 d) · `refresh.sh` apt clean + SERVICE CHECK (`reference/patching.md`).
Every script: `--check` first, then second run = 0 changes. Containers running per host identical before/after every prune; PROD 200s.

**Reclaimed ≈ 62 GB:** first prune 52.7 G (`.182` 14.6, `.181` 10.6, `.184` 9.7, `.180` 6.4, `.195` 5.2, `.191` 2.1, `.185` 2.0, `.193` 1.2,
`.183` 0.5, `.188` 0.2, `.192` 0.2) + `.183` by hand 5.0 G (92 % → 74 %) + GitLab bundled Prometheus 4.4 G. Highest root fs now 73 % (`.183`).
Freed blocks return to the thin pools through `discard=on` + the weekly fstrim.

🚨 **Found while building:**
- **R1** The first OpenSearch migration half-failed: `logs-90d` could not be created while `logs-30d`'s `ism_template` overlapped
  (same pattern, same priority), and the script deleted `logs-30d` without gating on the move — 3 indices pointed at a deleted
  policy for ~10 min. Repaired (step 5 now moves every non-90d `logs-*` index, idempotent); all three `logs-90d`, state `hot`.
  ⛔ **Never delete the old thing before proving the new thing took over.**
- **R2** `refresh.sh` service check proven with a positive control (cAdvisor stopped on `.182` during a SELFTEST run → named, others ok);
  the same stop independently fired `TargetDown@vm-gitrun-1` after 5 min and resolved when started — two instruments agreed.
- **R3** `grep -E "->|change"` = grep option error; twice in one session (`grep -e` / `--`). Same family as the `\|` lesson in `MAKE_MEMORIES`.

---

## 1. Why now: what the audit found that NOTHING alerted on

| # | Finding (measured Dec 11) | Would this phase have caught it? |
|---|---|---|
| **F1** | 🚨 **Traefik on `.184` was DOWN for ~67 h** (Dec 8 20:49 EST → Dec 11 15:40). `refresh.sh` ran `apt upgrade` (docker packages) at 20:47 and rebooted at 20:50; every other container came back, `traefik` stayed `Exited (0)` despite `restart=unless-stopped`. All public sites had no ingress. ✅ **Restarted by Andrew's call at 15:40**, then verified from the LAN: `cap` and `dionysus` return 200 with valid certs, Matomo `:8443` returns 200. ✅ Root cause **found and fixed Dec 31, 2026**: nightly logrotate used `docker kill --signal=USR1`, which marks the container manually stopped (`reference/patching.md`). 🔲 Not re-tested from off-LAN | **Yes.** A blackbox HTTPS probe fails within 2 min. ⭐ Also: `refresh.sh` reports DONE when uptime resets, so **"rebooted" was treated as "healthy"** |
| **F2** | `.183` SonarQube root disk **91 % (2.8 G free of 30 G)** | Yes, the disk warning fires on day 1. It's a ready-made positive control |
| **F3** | NAS backup target (`nas-*` CIFS storages) is **70.2 % full**, and nothing watches it (the hourly ZFS alert covers the pools only) | Yes, through pve-exporter storage metrics. No NAS change needed |
| F4 | CPU package **74 °C** at load ~3 (high 91 °C, crit 101 °C) | Trend and alert through node_exporter hwmon |
| F5 | No Docker host sets `log-opts`, so `json-file` logs grow without limit | Disk alerts; fix separately |
| F6 | Rancher's Alertmanager on `.187` routes to `"null"` (phase20 F14) | Out of scope today. It could later point at the new Alertmanager |
| F7 | `.181` GitLab runs its OWN bundled Prometheus + 6 exporters, all on `127.0.0.1` (481 MB RSS, 4.5 G disk) | Decide: reuse it, or rebind the exporters (Q6) |

## 2. Inventory: what exists (summary of `inventory_raw/pve_audit_2026.12/`)

- **Host `.150`:** PVE 9.2.24, kernel `7.0.14-26`, 48 thr / 187 GiB (86 free), pools 3/11/4 % ONLINE, 6 NVMe SMART PASSED (wear 1–4 %).
  Running `smartd`, `zfs-zed`, `postfix` (Gmail relay), `tailscaled`, and `zfs-capacity-alert.timer`. **No exporter, no PVE metric server, no API token.**
  Datacenter firewall `enable: 1`, **no `host.fw`**: only PVE's default management ports (22, 8006, …) are reachable from the LAN, so any exporter port needs a rule.
- **16 VMs, all running** (`qm list`). Agent-relevant facts:

| Host | Runs | Monitoring hooks already there | Constraint |
|---|---|---|---|
| `.180` QA | Docker 29.10: Capricorn QA (4) + Dionysus QA (2) | — | — |
| `.181` GitLab 19.6.2 | Omnibus | bundled Prometheus/AM/node/redis/pg/gitlab exporters on **localhost** | reconfigure = GitLab change |
| `.182` Runner | Docker (overlay2, containerd store **off on purpose**) | — | privileged socket |
| `.183` SonarQube | Docker: `sonarqube:community` | — | disk 91 % |
| `.184` WWW (PROD-LOCAL) | Docker: Traefik + Capricorn PROD (4) + Dionysus PROD (2) + Matomo (2) + splash | Traefik has **no metrics block** | `184.fw`: IN DROP except 80/443/8443 + SSH from 3 IPs; **OUT DROP LAN** — it cannot reach `.195`'s script server |
| `.185` Jenkins (on hold) | Jenkins `:8080`, Docker | Cockpit `:9090` | — |
| `.186` k3s/Redpanda | k3s v1.36.2 | Cockpit `:9090`; API `/readyz` returns **401** anonymously | ⛔ **FROZEN** |
| `.187` Rancher | K3s + rancher-monitoring | its node-exporter on **`:9796` answers from the LAN (1,652 series)** | kubeconfig stays on VM |
| `.191–.193` Swarm | Docker 29.7 Swarm, `capricorn` stack 4 services | — | Phase 16/17 reference; `onboot 0` |
| `.201–.205` CKA | kubeadm v1.35.8, 5/5 Ready | VIP `.206:6443/readyz` **200 anonymous**; kube-vip `:2112/metrics` open | ⛔ **`c03` reset point + `lab_check.sh` 422-check fingerprint.** Anything installed = drift, and a reset wipes it |
| `.195` workstation (Z8, NOT on the PVE host) | Docker dev stacks, script server | — | ⭐ different physical machine → the natural home for a dead-man check |

- Docker storage driver is **`overlayfs` (containerd image store)** on all Docker hosts except `.182` and `.195` (`overlay2`). That matters for cAdvisor (§4).
- `:9090` is **Cockpit** on most VMs, so nothing of ours listens there except on the new VM.
- Free address: **`.188`** by ARP (positive controls `.150` and `.187` read OCCUPIED; `.188–.190` free). VMID 188 = last octet.
- Log volume (measured): journald **0.1–0.7 MB/host/day**; Docker json logs ≈ 10–15 MB/day on `.180`/`.184`, < 2 MB/day on Swarm.
  **The whole lab writes well under 100 MB/day of raw logs.**

## 3. What we deploy, where, and how

**One new VM: `vm-monitoring-1`, VMID 188, `192.168.1.188`.** Cloned from template 9000 (`reference/vm_build.md`).
Docker compose stack, config-as-code in git. ⭐ Pull model throughout, so `.184` keeps its DMZ property: Prometheus connects IN,
and `.184` never initiates anything toward the LAN.

| Component | Version (pinned, checked Dec 11) | Role | Port (on .188) |
|---|---|---|---|
| Prometheus | **3.17.0** (Andrew Q9: latest over the 3.13.7 LTS) | scrape + TSDB + alert rules, **`retention.time=30d`, `retention.size=40GB`** | 9090 |
| Alertmanager | 0.35.1 | routing, grouping, silences; email + Telegram receivers **defined, routed to `null`** | 9093 |
| Grafana OSS | 13.4.0 | dashboards (provisioned from files) | 3000 |
| blackbox_exporter | 0.30.0 | HTTPS/TCP/ICMP probes: public sites, cert expiry, GitLab, SonarQube, k8s `/readyz` | 9115 |
| prometheus-pve-exporter | 3.12.0 | PVE API → guest up/down, CPU/RAM/disk/net per VM, storage (incl. NAS %), `onboot`, backup coverage | 9221 |
| node_exporter + cAdvisor | 1.13.1 / 0.61.1 | the monitoring VM watching itself | 9100 / 8081 |
| *(optional, Q2)* Loki + Alloy | 3.7.11 / 1.22.1 | 30-day logs (journald + Docker) | 3100 |

**Sizing for 30 days.** Projection; we measure it at +24 h, the way phase20 D5 did:
- Series: ~13 node_exporters × ~1.7 k (calibrated on `.187`'s 1,652) ≈ 22 k, plus cAdvisor ~10–13 k, pve ~1 k, blackbox/self/Traefik ~5 k,
  plus GitLab ~8 k if exposed. That's **≈ 45–60 k active series** at a 30 s interval.
- Disk: phase20 D5 measured **~7.9 KB/series/day** (140 k series → 1.1 GB/day), so **~0.4–0.5 GB/day, ≈ 12–15 GB for 30 d**.
  `retention.size=40GB` is the backstop (phase20 F15: the PVC size is a label, so only `retentionSize` caps anything). Logs < 5 GB/30 d.
- RAM: Prometheus ~1–1.5 GB (`.187` measured 956 MiB at 140 k), Grafana ~300 MB, Loki ~0.5–1 GB, the rest < 300 MB total.
- **VM: 6 vCPU / 16 GB / 150 GB thin disk** (was 4/8/100 before Q2 chose OpenSearch: + 4 GB heap + Dashboards ~1 GB; OpenSearch indexes ~1.5–3× raw, so < 10 GB for 30 d of logs). The host has 86 GB RAM free. vCPU goes to ~74 of 48 threads,
  which is acceptable per the measured utilisation in `reference/vm_standard.md`.
- **Placement:** `vm-critical` (mirror). ⭐ The monitor must survive the failure it reports: a dead `vm-ephemeral` stripe takes
  down 180/182/186/187/191–193 at once, and the monitor should not go with them. Config is rebuildable from git, history is not (Q1).
- `onboot 1`, `startup order=2` (up early, so it sees the others boot).
- Access: LAN only (`http://192.168.1.188:3000`), remote through the existing Tailscale subnet router on `.150`. Never forwarded.
  Grafana admin password → `PASSWORDS.md` (new entry).

**Repo layout** (follows `proxmox/build-scripts/rancher-k3s/` and `www/ubuntu/setup_*.sh`):
- `proxmox/build-scripts/monitoring/`: `1-provision-vm.sh` (runs on .195 → qm via ssh), `compose.yaml`, `prometheus/{prometheus.yml,rules/*.yml,tests/*.yml}`,
  `alertmanager/alertmanager.yml`, `blackbox/blackbox.yml`, `grafana/provisioning/{datasources,dashboards}/`, `grafana/dashboards/*.json` (pinned revisions),
  `secrets.example/` (the real `secrets/` lives ONLY on the VM and is gitignored).
- `www/ubuntu/setup_node_exporter.sh`, `www/ubuntu/setup_cadvisor.sh`: `--check`, idempotent, so a second run must report 0 changes.
  ⚠️ `.184` can't reach the script server, so its agents go by `scp` + `ssh bash` (still two steps, never `curl | bash`).

## 4. Agents and integrations per source

| Source | Agent / integration | Change on the target |
|---|---|---|
| **PVE host `.150`** | **pve-exporter on .188** via API token `pveexporter@pve!prometheus` (role **PVEAuditor**, read-only) — guests + storage + NAS %. **Plus node_exporter** (host CPU/temp/ZFS ARC/NIC) with a **textfile collector** for `zpool list` CAP + health (same numbers as the email timer), and **smartctl_exporter 0.15.0** for NVMe wear/temp/errors | new PVE user + token; apt/binary install; **`host.fw` with `IN ACCEPT -source 192.168.1.188 -p tcp -dport 9100,9633`** (rollback: delete the file) |
| **Docker VMs** `.180 .182 .183 .185 .191–.193` (+ `.195`) | node_exporter as a **native systemd binary** (`--collector.systemd --collector.processes`, needed by dashboard 1860) + **cAdvisor container** (`--docker_only`, heavy metric groups disabled, 30 s housekeeping) | 2 small services per host (~20 MB + ~100 MB RAM). ⚠️ cAdvisor on the containerd store: 0.61.1 supports it (cadvisor#3709); filesystem stats break only with a non-default `data-root` (#3976, we use the default). **Verified on `.180` first before rolling out** |
| **`.184` PROD** | same two agents **+ Traefik metrics** (`metrics.prometheus` on an internal entrypoint `:8082`, router labels on) → official dashboard 17346 | `184.fw`: `IN ACCEPT -source 192.168.1.188 -p tcp -dport 9100,8081,8082`. OUT rules untouched (the DMZ property holds; replies are conntrack-established, which SSH from .195 already proves). ⚠️ The Traefik static-config change = **one Traefik restart (seconds of public downtime)** (Q7) |
| **`.181` GitLab** | Rebind the bundled exporters to `0.0.0.0` in `gitlab.rb` (node 9100, gitlab-exporter 9168, workhorse 9229, gitaly 9236, redis 9121, pg 9187) + `monitoring_whitelist` for .188; scrape directly; import GitLab's own dashboards | `gitlab.rb` + `gitlab-ctl reconfigure` (Q6). Today's fallback is blackbox HTTP + pve-exporter VM metrics only |
| **`.187` Rancher** | scrape its existing node-exporter `:9796` (works today, zero change) + blackbox `https://rancher…` | **none** |
| **`.186` FROZEN** | **agentless**: pve-exporter VM metrics + blackbox TCP 6443 / SSH | **none** (Q4) |
| **`.201–.205` CKA** | **agentless**: pve-exporter per node + blackbox `https://192.168.1.206:6443/readyz` (200 anonymous today) + kube-vip `:2112/metrics` + TCP 6443 per control plane. The cluster stays exactly at `c03` | **none** (Q3). In-cluster kube-prometheus-stack is a better **Stage 3 CKA exercise** than an infra add-on |
| **NAS `.120` Synology** | Today: capacity via pve-exporter (`nas-*` storages). Later: snmp_exporter + dashboard 14284 (volume health, disk temps) | later: Andrew enables SNMPv3 in DSM |
| **Jenkins `.185`** (on hold) | host agents only; the Jenkins Prometheus plugin + dashboard 9964 when Phase 17 resumes | none today |

## 5. Dashboards (OSS templates, provisioned as files, customised for our assets)

Grafana.com IDs, **pinned revisions downloaded into git**, so an upstream edit can't change our dashboards silently. Customisation is
done in the provisioned copy: fixed datasource UID, our job names, `instance` relabelled to **hostname** (`vm-www-1`, not `192.168.1.184:9100`),
plus our own labels **`role`** (`prod|qa|ci|lab|k8s|infra`) and **`tier`** (`critical|ephemeral`) for filtering and alert routing.

| Dashboard | ID (rev) | Covers |
|---|---|---|
| **Lab Overview** (ours, built today) | — | ONE page: every host up/down, root-disk %, ZFS CAP, NAS %, public endpoint status + cert days, firing alerts. ⭐ The "what's wrong right now" page |
| Node Exporter Full | 1860 (rev 46, Oct 31 2026) | every Linux host + the PVE host |
| Proxmox via Prometheus | 10347 (rev 5) | host + all 16 guests: CPU/RAM/disk/net, storage usage |
| cAdvisor dashboard | 19792 (rev 6) | containers per host / compose project |
| Traefik Official Standalone | 17346 | `.184` requests, status codes, latency per router |
| Blackbox Exporter (HTTP prober) | 13659 | probe success, latency, TLS expiry (7587 is a 2018 graph-panel dashboard, so it's the fallback) |
| Alertmanager / Prometheus self-monitoring | 9578 / built-in Prometheus stats | the watchers watched |
| *(later)* GitLab omnibus, Synology 14284, Jenkins 9964, Loki logs | — | after Q2/Q6 |

✅ **Acceptance per dashboard:** every panel shows data for our hosts. Any "No data" panel is fixed in the JSON or removed, never left in place.

## 6. Alerting (rules as code in Prometheus; Grafana alerting not used)

Source: **awesome-prometheus-alerts** (node-exporter, cAdvisor, blackbox, Prometheus self-monitoring groups), **trimmed** to rules that fit
this lab and tuned. Every rule carries `severity` (`critical|warning|info`) + `role` + `tier`.

| Rule | Severity | Why (from this audit) |
|---|---|---|
| `EndpointDown`: blackbox HTTPS on cap/dionysus/www + GitLab/SonarQube/Rancher, 2 m | critical (prod) / warning | **F1**: 67 h unnoticed |
| `ProdContainerMissing`: expected `.184` containers not seen for 2 m | critical | F1, the container-level view |
| `TargetDown` / `HostDown` (`up == 0` 3 m; `pve_up == 0` for `onboot=1` guests) | critical | host or agent gone |
| `HostDiskWillFill` (< 10 % warn, < 5 % crit, `predict_linear` 24 h) | warning/critical | **F2**: fires on `.183` on day 1 |
| `ZfsPoolCapacity` ≥ 70 % warn / ≥ 80 % crit, pool not ONLINE | warning/critical | mirrors the existing email timer, now graphed |
| `NasStorageHigh` (`nas-*` ≥ 80 % warn / ≥ 90 % crit) | warning/critical | **F3**: 70 % today, unwatched |
| `NvmeSmart` (critical warning ≠ 0, media errors > 0, wear > 80 %), `HostTemp` > 85 °C | critical/warning | F4 + drive failure |
| `CpuSteal` > 10 % 10 m, memory < 10 % 5 m, `SystemdUnitFailed`, clock skew > 50 ms | warning | contention on an oversubscribed host |
| `TlsCertExpiry` < 14 d | warning | Let's Encrypt on `.184` |
| `K8sApiUnready`: CKA VIP `/readyz` ≠ 200 5 m, kube-vip down | warning (lab) | agentless k8s health |
| `Watchdog` (always firing) | none | dead-man heartbeat (see below) |
| Prometheus/Alertmanager self: rule-eval failures, TSDB compaction failures, notifications failing | warning | the watchers watched |

**Receivers: integrated, NOT enabled** (as directed):
- `email-gmail`: `smtp.gmail.com:587`, STARTTLS, `auth_password_file` (the Gmail app password already used by PVE, `PASSWORDS.md` → "Gmail SMTP Relay").
- `telegram`: `bot_token_file` + `chat_id` (needs a bot from @BotFather, which is Andrew's action, later).
- **Default route → `null`.** Enabling = edit the route (`critical` → email + telegram, `warning` → email), then `amtool check-config` and reload. Secret files are placeholders today.
- ⚠️ **Dead-man gap, stated now:** the monitor runs ON the host it watches, so if `.150` dies, nothing alerts. The fix (not enabled today) is the
  `Watchdog` alert → a heartbeat to something OFF the Z6: **healthchecks.io (free)** or a tiny checker on **`.195` (the Z8)**.

## 7. Build + test plan for today (~4–5 h of work, each step verified before the next)

| Step | Action | Proof it worked (measured, not assumed) |
|---|---|---|
| 1 | Provision VM 188 from 9000 (4c/8G/100G, `vm-critical`, onboot 1, order 2); `host_setup.sh` (`--no-nas`, nothing needs the NAS) | `df -h /` shows ~98 G **inside the guest**; `docker run hello-world`; SSH from `.150` once (refresh.sh host-key hazard) |
| 2 | PVE: `pveexporter@pve` + token (PVEAuditor, privsep on); token → `PASSWORDS.md` + VM secret file | `curl :9221/pve?target=192.168.1.150` from .188 lists all 16 guests + `nas-critical` |
| 3 | Compose stack up on .188 (Prometheus 3.17.0, AM, Grafana, blackbox, pve-exporter, self agents) | `promtool check config`, `amtool check-config`; all containers `Up`; Prometheus `/targets` |
| 4 | Agents: `.180` first (cAdvisor on the containerd store is the risk), then `.182 .183 .185 .191–.193 .195`; each script run twice | second run = **0 changes**; container series present for `.180` (cAdvisor works on `overlayfs`) |
| 5 | PVE host: node_exporter + zpool textfile + smartctl_exporter + `host.fw` rule (backup the file first) | scrape from .188 OK; **SSH + `:8006` from `.195` still work** (no lockout); `zpool` CAP series = `zpool list` |
| 6 | `.184`: `184.fw` IN rule (backup first), agents by scp, Traefik metrics (Q7: one restart, then verify 200s again) | targets UP; LAN 443 checks = 200 again; `.184 → 192.168.1.188` still **blocked** (DMZ re-proven) |
| 7 | Rules + `promtool test rules` unit tests for EndpointDown/DiskWillFill/ZfsPoolCapacity | unit tests pass; **live positive controls:** `.183` disk alert firing in the AM UI (real); `systemctl stop node_exporter` on `.182` → `TargetDown` fires → start → resolves |
| 8 | Dashboards provisioned + Lab Overview built | every panel has data (screenshot each) |
| 9 | Measure: active series, samples/s, TSDB bytes → 30-day projection; re-measure at +24 h | numbers written to this file (D5-style) |
| 10 | Docs: this file's BUILD RESULTS, `phases/INDEX.md` row, `MEMORY.md` §4 host row `.188`, `reference/vm_standard.md` onboot list | `tools/memory_budget.sh` passes |

**Rollback:** every target change is one file or one service (`host.fw` / `184.fw` restored from `.bak`; `systemctl disable --now node_exporter`;
`docker rm -f cadvisor`; `gitlab.rb` restored + reconfigure). The VM itself: `qm destroy 188 --purge`.

## 8. Questions for Andrew

Asked in chat on Dec 11. ✅ **Answered by Andrew, Dec 11 ~4:45 PM:**

| Q | Decision |
|---|---|
| Q1 placement | **`vm-critical`, NOT in `critical-nightly`** (config in git; metric history loss acceptable) |
| Q2 logs | **OpenSearch 3.10.1 + OpenSearch Dashboards 3.10.1, shipped by Fluent Bit 5.2.1, 30-day ISM delete policy**, also wired into Grafana (OpenSearch datasource). Chosen over the recommended Loki after the comparison in chat. ⚠️ Consequences: **VM grows to 6 vCPU / 16 GB / 150 GB** (OpenSearch heap 4 GB); `vm.max_map_count=262144`; it's a **push** model, so `.184`'s PROD logs need a narrow `OUT ACCEPT` to `.188:9200` in `184.fw` (asked separately when that step is reached; the same was true of Loki/Alloy). Built AFTER the metrics steps pass |
| Go-ahead | ✅ **"Go ahead"** (Andrew, Dec 11) |
| Q3 CKA `.201–.205` | **Agentless** (pve-exporter + VIP `/readyz` + kube-vip `:2112`); `c03` untouched |
| Q4 `.186` | **Agentless** |
| Q5 Swarm `.191–.193` | **Host-level** node_exporter + cAdvisor (not a Swarm stack) |
| Q6 GitLab `.181` | **Rebind the bundled exporters** for `.188` via `gitlab.rb` + reconfigure; keep the bundled Prometheus for now |
| Q7 `.184` | **All:** `184.fw` IN rule from `.188` only, agents, Traefik metrics (one Traefik restart in the build) |
| Q8 PVE host | **Yes:** node_exporter + zpool textfile + smartctl_exporter + `host.fw` (backup first; verify SSH + `:8006` straight after) |
| Q9 Prometheus | **3.17.0 latest** (not the LTS) — ⚠️ consequence: 6-week minor cycle, so plan an upgrade path rather than a year of patches |
| Q10 `inventory_raw/` | **Gitignore it** (private GitLab mirror only) |

## 9. Things I Know (Andrew)

*(for Andrew to add)*

## 10. Research sources (Dec 11, 2026)

prometheus.io/download + LTS page (3.13 LTS → Jul 2027) · github prometheus/alertmanager 0.35.1, node_exporter 1.13.1, blackbox 0.30.0 ·
prometheus-pve/prometheus-pve-exporter 3.12.0 (PVEAuditor token, multi-target `/pve`) · google/cadvisor 0.61.1, #3709 (containerd snapshotter), #3976 (data-root) ·
grafana.com 13.4.0; dashboards 1860 r46, 10347 r5, 19792 r6, 17346, 7587/13659 · samber/awesome-prometheus-alerts ·
Alertmanager `email_config`/`telegram_config` (`*_file` secrets) · GitLab "Using an external Prometheus server" · Traefik v3 metrics docs ·
Loki 3.7 retention (compactor `retention_enabled` + 24 h index period).
