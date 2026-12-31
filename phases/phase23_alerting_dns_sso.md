# Phase 23: Alerting ON + local DNS (CoreDNS) + SSO (Keycloak)

**Created:** December 11, 2026 — 7:15 PM EST · **Status:** 🔵 APPROVED 7:30 PM ("go") — A ✅ · B ✅ built (client DNS step pending) · C ✅ Keycloak live, 6 apps on SSO (Grafana, OSD, PVE, GitLab, Rancher, SonarQube)

**Decisions (Andrew, Dec 11):** Q1 dead-man = **healthchecks.io**. Q2 TLS = **Let's Encrypt via Route53 DNS-01** (zone-limited IAM key).
Q3 DNS clients = **whole house via the router DHCP: `.188`, `.195`, `8.8.8.8`** (Andrew: *"if the local DNS is not working or slow it
should just use normal google 8.8.8.8 or Verizon"*) + check the router's IPv6 DNS advertisement (it would bypass CoreDNS). Router
change only AFTER both CoreDNS instances are proven. Consequence accepted: some non-Apple clients may occasionally ask 8.8.8.8 for a
`*.lab.` name and miss; public names (incl. `monitor.`/`rancher.`) always resolve.
**Scope:** INFRASTRUCTURE layer. Order is a dependency chain: alerts first (Phase 22 is worthless while every route ends at
`null`), DNS second (stable names), SSO third (OIDC needs stable names and, for some clients, HTTPS).
🙋 *"I have $100 in tokens until midnight — what's the best thing we can add?"* → AskQuestion: all three, Keycloak, Telegram.

## A. Alerting ON (~30–45 min)
- Alertmanager routes: **critical → Telegram + email**, **warning → email**, `info` → nothing, `Watchdog` → dead-man (below).
  Receivers already defined in `stack/alertmanager/alertmanager.yml`; secrets into `/opt/monitoring/secrets/alertmanager/`.
- Gmail app password: the PVE relay's (`PASSWORDS.md` → Gmail SMTP Relay) — test that it still works before relying on it.
- Telegram: bot from @BotFather (Andrew) → token; chat id from `getUpdates` after Andrew messages the bot.
- **Dead-man switch** (the monitor runs on the host it watches): options in §Q1.
- Proof: a synthetic critical alert (`amtool alert add`) reaches Telegram + email; resolves; a warning reaches email only;
  repeat/grouping sane (critical repeat 1 h, warning 4 h; inhibit already in place).

## B. Local DNS — CoreDNS (~1–1.5 h)
- **Two instances** for redundancy: `.188` (on the Z6) and `.195` (the Z8 — different hardware), CoreDNS container, config in git.
- **No split-horizon takeover of the public zone** (being authoritative for `gothamtechnologies.com` would black-hole every public
  record not copied in). Instead the `hosts` plugin with `fallthrough`: answer the lab names, forward everything else to 1.1.1.1/8.8.8.8.
  - Public names that point at private IPs (the F16 victims): `monitor.`, `rancher.`, `hello-rancher.`, `gitlab.` → answered locally.
  - New internal zone **`lab.gothamtechnologies.com`**: one name per host (`pve`, `gitlab`, `runner`, `sonar`, `www`, `jenkins`,
    `k3s-redpanda`, `rancher`, `monitor`, `swarm-1..3`, `cka-control-1..3`, `cka-worker-1..2`, `cka-vip`, `nas`, `dev`) + `sso`.
  - Metrics (`:9153`) → Prometheus + a probe per instance + alert `DnsDown`.
- **Lab VMs keep 8.8.8.8** (no fleet change tonight). **The router's DHCP hands out both CoreDNS IPs** to the household — Andrew's
  change in the router UI; until then a Mac can set them by hand. Rollback = router back to its own DNS.
- Proof: `dig @.188` / `dig @.195` for lab + public names; `dig @8.8.8.8` unchanged; one instance stopped → the other answers.

## C. SSO — Keycloak (~2–2.5 h)
- **New VM `vm-sso-1` VMID 189 `.189`** (2 vCPU / 4 GB / 40 GB, `vm-critical`, `onboot 1`) via the Phase 22 provisioning script —
  identity must not share a fate with the monitoring VM. Keycloak (latest 26.x) + PostgreSQL, compose, config in git.
- Realm `lab`, user `andrew` (+ MFA optional), groups `lab-admins`, `lab-viewers`. Clients, in order of value / effort:
  1. **Grafana** (generic OAuth, role from group) 2. **OpenSearch Dashboards** (OIDC in the security plugin) 3. **Proxmox VE**
  (OpenID realm) 4. **GitLab** (omniauth openid_connect) 5. **Rancher** 6. SonarQube (community: SAML/OIDC plugin) — as time allows.
- **Every app keeps its local `admin` as break-glass** (a dead Keycloak must not lock you out of the lab).
- TLS: §Q2.
- Proof per app: login via Keycloak works, group → role correct, local admin still works, Keycloak stopped → local admin still works.

## Questions for Andrew
- **Q1 dead-man:** (a) **healthchecks.io** free account — external, also catches a house power/internet loss, notifies by
  Telegram/email itself; Alertmanager pings it every minute. (b) a small checker on `.195` (Z8) — no account, but dies with the house.
- **Q2 TLS for SSO:** (a) **Let's Encrypt via Route53 DNS-01** — real trusted certs for internal names (`*.lab.gothamtechnologies.com`)
  without exposing anything; needs an IAM key limited to that zone. (b) Keycloak over plain HTTP on the LAN (fastest; some clients
  — GitLab/Rancher — may refuse a non-HTTPS issuer). (c) self-signed CA (every client must trust it).
- **Q3 router:** can you change the router's DHCP DNS servers tonight (I'll give the two IPs)?

## ✅ A — RESULTS (Dec 11, by ~7:40 PM)
- `alertmanager.yml` live: `Watchdog` → `deadman` (webhook, `url_file`, every ~1–3 min); `severity=critical` → `email-and-telegram`
  (repeat 1 h); `severity=warning` → `email-gmail` (repeat 12 h); everything else → `null`.
- Secrets (0600, never in git) in `/opt/monitoring/secrets/alertmanager/`: `smtp_password` (the PVE Gmail relay app password —
  SMTP login re-tested OK), `telegram_bot_token` (@GothamLabAlerts_bot), `telegram_chat_id` (channel GothamLabAlerts, bot is admin),
  `healthchecks_url` (healthchecks.io check). 🙋 Set the HC check to **Period 5 min / Grace 5 min**.
- Proof: synthetic critical → email + Telegram; synthetic warning → email only; both resolved; `alertmanager_notifications_failed_total` 0.

## ✅ B — RESULTS (Dec 11, ~7:40–8:00 PM)
**Built:** CoreDNS 1.15.0 on `.188` (dns1, `/opt/coredns`) and `.195` (dns2, run from the repo), `restart: always`, bound to the host
IP only (`192.168.1.x:53` udp+tcp, `:9153` metrics — systemd-resolved keeps `127.0.0.53`).
- Files: `proxmox/build-scripts/monitoring/dns/{Corefile→config/,config/lab.hosts,compose.yaml,Dockerfile}` + `5-deploy-dns.sh`.
- **Config baked into a local image `lab/coredns:1.15.0`** (not bind-mounted): on `.195` the repo is CIFS mounted `nofail` with no
  ordering against `docker.service` — after a reboot a bind mount would come up empty (or Docker would mkdir under the mountpoint),
  and a NAS outage would take dns2 with it. Edit `lab.hosts` → run `5-deploy-dns.sh` (rebuild; dns2 only touched after dns1 answers).
- Corefile: `hosts lab.hosts { fallthrough }` → `forward . 8.8.8.8 1.1.1.1 8.8.4.4 { policy sequential }`, `cache 300 (denial 30)`,
  `prometheus :9153`, `loop`, `reload`. **Not authoritative** for `gothamtechnologies.com` — unlisted names go to the public DNS.
- `lab.hosts`: F16 names (`monitor.`→.188, `rancher.`/`hello-rancher.`→.187, `gitlab.`→.181) + `*.lab.gothamtechnologies.com`
  (short name + VM name per host, `.120`–`.206`, `sso.`→.189 ahead of Part C). **`cap.`/`dionysus.`/`www.` deliberately NOT listed**
  (LAN answer → Traefik logs a LAN IP → Matomo's WAN-IP exclusion of Andrew breaks).

**Proven:**
| Test | dns1 .188 | dns2 .195 |
|---|---|---|
| `pve.lab` / `monitor.` / `www.google.com` | .150 / .188 / public | .150 / .188 / public |
| `cap.` = public answer (bullpup.ddns.net → 108.6.178.182) | ✅ | ✅ |
| unknown `nosuch.lab.` → NXDOMAIN · PTR `.181` · TCP · AAAA | ✅ | ✅ |
| reached from another LAN host (.180) | ✅ | ✅ |
| cached lookup | 0 ms | 0 ms |
- **Failover drill** (glibc client, resolvers `.195, .188, 8.8.8.8`, `timeout:1`): both up ✅ · .195 stopped → lab + public ✅ ·
  both stopped → public ✅ via 8.8.8.8, lab names fail (expected) · restored ✅.
- **Monitoring:** jobs `probe_dns_lab` (blackbox `dns_lab`: `pve.lab.` must answer `.150` — a lab-ONLY name, so it **fails against
  8.8.8.8**, proven), `probe_dns_public` (`www.google.com`), `coredns` (:9153). Rules `35-dns.yml`: `DnsServerDown` (warning, one
  server, only while the other is fine) · `DnsAllLocalDown` (critical, both) · `DnsSlow` (warning, >300 ms avg 10 min). Generic
  `EndpointDown`/`TargetDown` exclude DNS (one alert, not three). 2 promtool cases (one down / both down). **Live drill:** dns2 stopped
  19:49:33 → `DnsServerDown dns2 warning` in Alertmanager 19:52:10 → restarted → resolved.
- `2-deploy-stack.sh` now also validates (`--config.check`) and reloads (SIGHUP) blackbox — it read its config only at start before.
- Grafana: community **CoreDNS 14981 rev 2** pinned (`services/coredns.json`); `fetch-dashboards.py` gained `DROP_EXPR` (DNSSEC
  queries) and `EXPR_SUB` (CoreDNS ≥1.11 renamed `coredns_forward_*` → `coredns_proxy_*{proxy_name="forward"}`); every query checked
  live. Alertmanager dashboard's stale "routed to null" no-value text fixed.

**F17 — the router advertises an IPv6 DNS server.** The G3100 sends Router Advertisements on the LAN (prefix `2600:4040:9c76:e200::/64`)
with RDNSS `2600:4040:9c76:e200::1` (itself). Seen on `.188`: `DNS Servers: 8.8.8.8 8.8.4.4 2600:4040:9c76:e200::1`. Phones and Macs
take IPv6 + IPv4 resolvers together and may ask the router's — which drops the F16 names and knows nothing of `*.lab.` — so the DHCPv4
change alone is not enough. `.195` has IPv6 disabled (`disable_ipv6=1`).

**F18 — the G3100 cannot hand out custom DNS servers.** Its *IPv4 Address Distribution* (DHCP) page has only start/end IP, WINS and
lease time (Fios Router 3.1 manual §6.2g; r/pihole 2023, pi-hole discourse 2022) — clients always get `192.168.1.1`, and RDNSS
always advertises the router (no LAN-side IPv6 DNS field; Verizon support's only fix is disabling IPv6). The only DNS knob is the
**WAN-side** *Broadband Connection → Settings → IPv4 DNS* (2 addresses) = where the router's own resolver forwards. Its resolver has
**DNS Rebind Protection** on (*Advanced → DNS Server*) — the F16 cause: private-IP answers are dropped. So Q3's "router DHCP hands out
.188/.195/8.8.8.8" is impossible as designed. Options put to Andrew Dec 11: per-device DNS (Mac/iPhone) vs router forwarding to
CoreDNS (needs rebind protection off; no 8.8.8.8 fallback) vs CoreDNS-side DHCP (rejected: house DHCP on lab infra).

**Router / client step (Andrew) — pending decision.**

## ✅ C — RESULTS (Dec 11, ~8:00–9:25 PM): Keycloak live, six apps on SSO
**Decisions:** hostname **`sso.gothamtechnologies.com`** — public Route53 A → `192.168.1.189` (created via CLI, change
`C063509138O2819SL2Q9J`), because the OIDC *clients* call Keycloak server-side and lab VMs resolve via 8.8.8.8 (a `*.lab` name would
need a hosts entry on every app host); also in CoreDNS `lab.hosts`. IAM user **`acme-dns-lab`** created by Andrew in the console
(inline policy `acme-route53-txt-gothamtechnologies`; key ID + secret in PASSWORDS.md). Proven scoped: reads the
zone, **A-record write → AccessDenied**. The `terraform-deployer` key on `.195` is NOT copied anywhere.

**Built:** VM **`vm-sso-1` 189 `.189`** (2c/4G/40G, `vm-critical`, onboot order 3) via `proxmox/build-scripts/sso/1-provision-vm.sh`
(copy of the monitoring recipe) + `host_setup.sh --no-nas --server`. Stack `/opt/sso` (`sso/stack/compose.yaml`):
- **Traefik v3.8.2** — file provider (no docker.sock), :80→:443 redirect, Let's Encrypt **DNS-01 via Route53** (cert issued in 82 s,
  `CN=sso.gothamtechnologies.com`, issuer LE YR1, expires 2027-03-12, auto-renew), `/metrics`+`/ping` on :8082.
- **Keycloak 26.8.2** (`start`, `KC_HOSTNAME=https://sso.gothamtechnologies.com`, `KC_PROXY_HEADERS=xforwarded`, HTTP only inside the
  compose network), management :9000 (`/health`, `/metrics` — no admin API). **PostgreSQL 17.12-alpine**.
- `sso/2-deploy-keycloak.sh` — sync, secrets (DB + bootstrap generated on the VM; AWS key piped from PASSWORDS.md, never printed),
  up, wait ready, **permanent master admin `admin`** (password: PASSWORDS.md § SSO — Keycloak) created and the temporary `bootstrap` admin deleted.
- `sso/3-configure-realm.sh` → `stack/realm/configure.sh` (kcadm, idempotent — 2nd run all `ok`): realm **`lab`** (brute-force
  protection, 8 h idle / 24 h max, remember-me 7 d / 30 d), client scope **`groups`** (claim `groups[]`, default for every client),
  groups **`lab-admins`**/**`lab-viewers`**, user **`andrew`** ∈ lab-admins. Clients get a secret file on .189 that is **piped
  host-to-host** to the app (`handoff`, owner = the app's uid).

**Grafana (client 1):** generic OAuth in `monitoring/stack/compose.yaml` (PKCE, `groups` → `lab-admins`=GrafanaAdmin,
`lab-viewers`=Viewer, **strict**: no group = refused), secret `/opt/monitoring/secrets/grafana_oauth_client_secret` (472:0 0600),
sign-out also ends the Keycloak session. Button "Sign in with Gotham Lab SSO". **Proven (curl, real redirects):** Grafana → Keycloak
(S256) → andrew logs in → callback → `login=andrew, isGrafanaAdmin=true, Main Org Admin`; throwaway user with no group → bounced to
`/login`, `/api/user` 401 (user deleted); **Keycloak stopped → local `admin` still logs in** (Keycloak restarted, UP).

**Monitoring:** `.189` node_exporter / cAdvisor / Fluent Bit (`--role infra`); jobs `keycloak` (:9000) and `traefik` (+ .189:8082);
probe `sso-keycloak` (OIDC discovery over the real cert, 200, 90 d left → `TlsCertExpiringSoon` covers renewal failure).

**Note:** `.195` cannot resolve `sso.` itself (its first resolver is the router → F16 drop); changing `.195` DNS is outside the project
dir rule — browsers need the per-device DNS from § B to reach the login page.

### ✅ All six apps on SSO (Dec 11, ~8:35–9:25 PM) — each proven end-to-end with curl following the real redirects
| App | How | Group → role | Break-glass (verified) |
|---|---|---|---|
| **Grafana** .188:3000 | generic OAuth, PKCE | lab-admins → GrafanaAdmin, lab-viewers → Viewer, none → refused | local `admin` (also with Keycloak stopped) |
| **OpenSearch Dashboards** .188:5601 | security plugin `openid` + `basicauth` (two buttons); OpenSearch `openid_auth_domain` (bootstrap.sh step 6) | lab-admins → all_access; lab-viewers → readall + kibana_user | `admin`; fluentbit/grafana internal users unaffected (ingest continued) |
| **Proxmox VE** .150:8006 | OpenID realm `keycloak` (`3-configure-realm.sh`), users `andrew@keycloak`, groups `<g>-keycloak` synced each login | lab-admins-keycloak → Administrator on `/`; lab-viewers-keycloak → PVEAuditor | `root@pam` |
| **GitLab CE** 19.6.2 .181 | omniauth `openid_connect` block (`sso/gitlab/omniauth.rb`) between markers in gitlab.rb, PKCE, secret in `/etc/gitlab/oidc_client_secret`; reconfigure only on change | CE has no group sync → andrew promoted to admin once by the script | `root` |
| **Rancher** 2.15.2 .187 | provider `keycloakoidc` via `sso/4-rancher-sso.sh` (configureTest → curl login → testAndApply), access **restricted** to lab-admins/lab-viewers | lab-admins → global `admin`; lab-viewers → `user-base` | local `admin` (now ALSO linked to andrew's Keycloak identity — Rancher's design) |
| **SonarQube** CB 26.1 .183 | **SAML** (Community has no OIDC) via `sso/5-sonarqube-sso.sh`; Keycloak SAML client signs assertion + document | SAML `groups` → SonarQube groups of the same name: lab-admins = global Administer | local `admin` |

**Gotchas found (each fixed in the scripts):**
- OpenSearch `openid_connect_idp.enable_ssl` with no CA list falls back to the (empty, PEM-configured) transport truststore and the
  auth domain never initialises → `pemtrustedcas_filepath: /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem`.
- Proxmox resolves via the router (F16 drop) → `/etc/hosts` line `192.168.1.189 sso.gothamtechnologies.com` on .150 (backup
  `/etc/hosts.bak-p23-*`); no DNS dependency at boot.
- Rancher's `redirectUrl` has empty `scope=`/`state=` — the UI fills them; without `scope=openid` Keycloak returns no id_token
  (`no id_token field in oauth2 token`). Login entry in 2.15 is `/v1-oidc/keycloakoidc?scope=…&state=…`.
- The Rancher pod has `SSL_CERT_DIR=/etc/rancher/ssl` (private CA) — curl in the pod fails, Go still loads `/etc/ssl/ca-bundle.pem`.
- GitLab named the first SSO user `andrew1` and SonarQube `andrew62002` (no clash existed) → renamed to `andrew`; both match
  on the external identity, re-login verified.
- `kcadm` without `-r lab` queries `master` → realm script exited silently; output filters (`| grep`) had hidden the exit code.

**Portal:** new card **Single sign-on** (Keycloak account page, live dot = `sso-keycloak` probe); Alertmanager card text
"sending: off" → "critical → Telegram + email".

**Not done / later:** per-device DNS on Andrew's Macs/iPhone (§ B — needed for the browser to reach `sso.`); MFA (OTP) for andrew;
Jenkins (.185) not in scope.

## ⚠️ B REVISED (Dec 11, ~9:30–9:50 PM) — nothing may depend on `.195`
🙋 Andrew: *".195 is an Ubuntu VM on VMware Desktop and I often pause it … make .188 the primary and 8.8.8.8 the fallback on
all servers and services … nothing should rely on .195 — this is a big oversight."* Correct: dns2 on `.195` was a mistake (and its
paused state would also have emailed DnsServerDown / TargetDown warnings every time).
- **dns2 removed** (container, image, probe target, `coredns` job target, `dns2.lab` name). `5-deploy-dns.sh` deploys `.188` only.
  Rules: `DnsServerDown` + `DnsAllLocalDown` → one **`DnsDown`** (critical); if the whole of `.188` is down, the healthchecks.io
  dead-man covers it. promtool cases rewritten.
- **`.195` never alerts** (`tier: external`): excluded from HostDown, TargetDown, EndpointDown, the portal "targets down" summary
  and the Lab Overview "Targets down" stat; still scraped and on the dashboards. promtool case: paused 60 min → no alert.
- **All lab servers resolve via `.188` with 8.8.8.8 alongside** — `www/ubuntu/setup_lab_dns.sh` (idempotent, `--check`,
  `--remove`): ONE systemd-resolved drop-in `/etc/systemd/resolved.conf.d/lab-dns.conf` → `DNS=192.168.1.188` as the **global**
  server; each link keeps its 8.8.8.8 (netplan / NetworkManager untouched). resolved queries both and takes the first SUCCESSFUL
  answer → lab names from `.188`, public names from whichever is first. **Why not a server list (`.188, 8.8.8.8`)**: tried on
  `.180` first — resolved stays on whichever server answered last, so it sat on 8.8.8.8 and `pve.lab` failed; after any `.188`
  outage every host would stay on 8.8.8.8 until a reboot. **Outage drill on `.180`** (CoreDNS stopped): public names 19–22 ms,
  `pve.lab` fails (expected), CoreDNS back → `pve.lab` 4 ms at once.
  Applied: `.180 .181 .182 .183 .185 .187 .188 .189 .191 .192 .193` (all `pve.lab` → .150). **Not**: `.184` (DMZ, cannot reach the
  LAN), `.186` (frozen), `.201–.205` (CKA reset point), `.195` (workstation). Docker: new containers get
  `nameserver 192.168.1.188 / 8.8.8.8`; running ones keep theirs until recreated. k3s CoreDNS on .187 picks it up on its next restart.
- **PVE `.150`**: `/etc/resolv.conf` → `nameserver 192.168.1.188`, `nameserver 8.8.8.8`, `options timeout:1 attempts:2` (was the
  router `192.168.1.1`, the F16 culprit; backup `/etc/resolv.conf.bak-p23-*`). glibc = strict order, so a down `.188` (e.g. at boot
  before VM 188 starts) costs ~1 s per lookup. ⚠️ The PVE GUI DNS panel rewrites the file WITHOUT the `options` line. The
  `/etc/hosts` sso line stays (no DNS dependency for the OpenID realm).
- **Andrew's devices**: manual DNS `192.168.1.188`, `8.8.8.8` (no `.195`).
- Remaining `.195` references are build-time only (script server `http://192.168.1.195/ubuntu`, which has the offline
  `ubuntu_local` / `fedora_local` kits) and `.195`'s own monitoring targets.

## ✅ SSO + DNS monitoring (Dec 11, ~9:50–10:05 PM)
- **Keycloak events**: realm `lab` stores user + admin events 30 d (admin UI → Events); `jboss-logging` listener at INFO
  (`KC_SPI_EVENTS_LISTENER__JBOSS_LOGGING__SUCCESS_LEVEL`) → Fluent Bit → OpenSearch; `KC_EVENT_METRICS_USER_ENABLED` →
  `keycloak_user_events_total{event,error,realm}` in Prometheus. Client IPs are real (Traefik X-Forwarded-For).
- **Fluent Bit `lab.lua`**: Keycloak `[org.keycloak.events]` lines → `kc_event kc_user kc_client kc_ip kc_error kc_realm`
  (deployed on .189; other hosts pick it up on their next `setup_fluentbit.sh` run — harmless there).
- **OpenSearch Dashboards #13 "SSO (Keycloak, .189) & DNS"**: logins / failed logins, events over time, by user / app,
  failures by user / IP / reason, containers, login-event search, Keycloak warnings, CoreDNS.
- **Grafana `lab/sso-dns.json` "SSO & DNS"** (24 panels, every query checked live): SSO page up, cert days, logins / failures 24 h,
  heap, login events, Traefik status + p50/p95, Keycloak outcomes, DB pool, JVM, container memory; DNS up, qps, cache hit, hosts
  entries, SERVFAIL, probe time, by type / rcode, upstream p95. (Official Keycloak dashboards 23338/23339 need k8s labels — not used.)
- **Rule `36-sso.yml` `SsoLoginFailures`** (>10 failed in 15 min, warning) + promtool case. SSO page down = EndpointDown (warning).
- Lab Overview: "PROD requests (Traefik .184)" pinned to `instance="vm-www-1"` (it had started summing .189).
- **Portal**: + "SSO & DNS dashboard", "Lab DNS" (CoreDNS icon), "Keycloak admin" console card; OSD card says 13 dashboards.
- **Break-glass re-verified** (login endpoints, passwords from PASSWORDS.md): Grafana 200 · OSD 200 · PVE root@pam 200 · GitLab
  root (git over HTTP) OK · Rancher 201 · SonarQube 200 · Keycloak master admin 200.

## ✅ Lab sites — plain names + edge proxy (Dec 11, ~10:00–10:30 PM) — replaces the `*.lab` names
🙋 Andrew: *"I did not know you were adding 'lab' to the DNS names … I thought I could add hostnames to a local DNS and have them
route locally, and if they do not exist it would check 8.8.8.8 → Route53 … e.g. games.gothamtechnologies.com on .250 … many names
to the same IP on different ports … the 'lab' path is longer to type and does not work with SSO."* — Correct. `.lab` was my
collision-avoidance choice, listed in the plan but never called out. Andrew chose: full redesign, remove `.lab`.
- **What DNS can and cannot do:** CoreDNS answers ANY name listed (no `.lab` needed) and forwards everything else to
  8.8.8.8 → Route53. DNS never carries a port → many names on one IP/different ports needs a **reverse proxy** routing by name.
  The same proxy gives every app ONE clean URL, which is what SSO needs (the URL registered in Keycloak must be the one typed).
- **Edge proxy = Traefik on vm-sso-1 (.189)**: `providers.file.directory` (`dynamic/sso.yml` + generated `dynamic/sites.yml`);
  `websecure` default TLS = Let's Encrypt **wildcard `*.gothamtechnologies.com`** (DNS-01, same `acme-dns-lab` key — its policy
  allows `_acme-challenge.*`; issued Dec 11, expires 2027-03-12, auto-renew). Keycloak keeps its own `sso.` cert.
- **Registry `proxmox/build-scripts/sites/sites.txt`** (`name  backend  [insecure]`) → **`sites/deploy-sites.sh`**: validates
  (syntax, reserved cap/dionysus/www/sso, **refuses any name Route53 already has**), regenerates the `### BEGIN sites` block of
  `lab.hosts` (every name → .189) and `traefik/dynamic/sites.yml`, deploys Traefik (restart only if `traefik.yml` changed) and
  CoreDNS, then tests each name (DNS → .189, HTTPS 2xx/3xx, issuer Let's Encrypt). Idempotent; `--check`.
- **Sites now**: `https://grafana.` (→ .188:3000) · `logs.` (OSD, .188:5601) · `prometheus.` (.188:9091) · `alerts.` (.188:9093) ·
  `sonar.` (.183:9000) · `pve.` (.150:8006, insecure backend) — all `.gothamtechnologies.com`, all tested OK.
- **`lab.hosts`** = only names NOT in Route53: machines by VM hostname (`vm-gitlab-1.gothamtechnologies.com`, `nas.`,
  `docker-swarm-1.`, `cka-vip.` …) + the generated sites block. `.lab` names and the F16 duplicates (`monitor. gitlab. rancher. sso.`
  — CoreDNS gets them from Route53 through the forwarder) removed. `5-deploy-dns.sh` refuses any `lab.hosts` name Route53 answers.
  DNS probe now asks `vm-monitoring-1.gothamtechnologies.com` (local-only).
- **SSO re-registered on the new names**: Grafana `GF_SERVER_ROOT_URL=https://grafana.gothamtechnologies.com/`; OSD
  `base_redirect_url=https://logs.…`; SonarQube `serverBaseURL=https://sonar.…` (admin API still direct); Proxmox redirect list
  `https://pve.…*`, `https://192.168.1.150:8006*`, `https://proxmox.…:8006*`. **E2E proven on each new URL**: Grafana andrew
  GrafanaAdmin · OSD andrew all_access · PVE andrew@keycloak ticket · SonarQube andrew Administer. GitLab / Rancher / Keycloak
  keep their Route53 names (already SSO). SSO works ONLY on the canonical URL of each app (by design of OIDC/SAML redirects).
- **Monitoring**: probes `edge-{grafana,logs,prometheus,alerts,sonar,pve}` through the proxy (EndpointDown warns if a route
  breaks); blackbox recreated so it resolves through the lab DNS. **Portal** links → the HTTPS names.
- **Limits**: local names only on devices using `.188` (lab servers, Andrew's desktop) — not on LTE (Tailscale split DNS later).
  `.189` down → proxied names down; direct `IP:port` + local admins still work. noVNC console via `pve.` not yet tried in a browser.
- **Add a site**: one line in `sites.txt` (e.g. `games  http://192.168.1.250:8081`), run `deploy-sites.sh`, open
  `https://games.gothamtechnologies.com`. Needs the app to tolerate a proxy (most do); for SSO, register that URL in Keycloak.

## ✅ vm-edge-1 (.190) — DNS + site proxy on their own VM (Dec 11, ~10:20–10:45 PM)
🙋 Andrew asked why DNS ran on the monitoring VM and the proxy on the SSO server; chose a dedicated edge VM. Reason: role
mixing — monitoring should watch the infrastructure from OUTSIDE, and the SSO server should not be everyone's front door; one VM
restart took two roles down. (All VMs share the Z6, so this protects against VM-level failures, not host failure.)
- **VM 190 `vm-edge-1` `.190`** — 2c / 2 GB / 20 GB, `vm-critical`, `onboot 1`, **`startup order=1`** (with GitLab) —
  `edge/1-provision-vm.sh` + `host_setup.sh --no-nas --server` + node_exporter, cAdvisor, Fluent Bit (`--role infra`), retention
  (`--profile standard`).
- **`proxmox/build-scripts/edge/`** (one place): `compose.yaml` (coredns + traefik), `dns/` (Dockerfile, Corefile, lab.hosts —
  moved from `monitoring/dns`), `traefik/` (traefik.yml with the wildcard default TLS, `dynamic/sites.yml` generated), `sites.txt`
  (moved from `sites/`), **`deploy.sh`** = validate (Route53 clash check on sites AND lab.hosts) → generate → rsync `/opt/edge` →
  AWS key from PASSWORDS.md → `compose up --build` → test DNS + every site. Replaces `sites/deploy-sites.sh` and
  `monitoring/5-deploy-dns.sh` (deleted). Own wildcard cert issued on .190 (~80 s).
- **Cutover (no lookup lost)**: edge up and tested → `.188` CoreDNS fed the same data (transitional, for Andrew's desktop) →
  `setup_lab_dns.sh` now `DNS=192.168.1.190` on 12 servers (`.180–.183 .185 .187–.193`) → PVE `/etc/resolv.conf` `nameserver
  192.168.1.190` → monitoring retargeted (CoreDNS job + probes `.190`, `vm-edge-1` node/cadvisor/fluentbit/traefik, DnsDown text,
  dns_lab query `vm-edge-1.` → .190, SSO & DNS dashboard gains "Edge proxy — requests / p95 by site", OSD dashboard #13 scope
  `host:vm-sso-1 or host:vm-edge-1`), blackbox recreated → `.189` Traefik back to **Keycloak only** (`dynamic/sso.yml`; a site name
  there now 404).
- **Proven after cutover**: SSO E2E via the edge on grafana / logs / pve / sonar (andrew admin everywhere); all `vm-edge-1`
  targets, both DNS probes, six `edge-*` probes = 1; only Watchdog firing. `DnsDown` is now evaluated from `.188`, i.e. it also
  fires when the whole edge VM is down.
- ✅ Transitional CoreDNS on `.188` removed (container, image, `/opt/coredns`) after Andrew switched his Windows desktop to
  `192.168.1.190` (Dec 11, ~10:50 PM). `.188` itself resolves through the edge.

## ✅ Review gaps closed (Dec 11, ~10:40 PM)
🙋 *"Do we have a strong, logical, standard setup?"* — yes, with two real gaps found on the new VMs (both oversights):
- **Patching**: `refresh.sh` `VMS=()` lacked `.188 .189 .190` → added; deployed to `/usr/local/bin/refresh.sh` on `.150`
  (md5 `9b234819…` both sides; backup `/root/refresh.sh.pre-2026-12-11`). PVE root SSH + sudo to all three verified.
- **Backups**: `critical-nightly` (02:30, nas-critical, keep-last 7) `vmid 183,185` → **`183,185,189,190`** (Keycloak DB = users,
  passwords, future OTP; edge for fast restore). First backups run at once: 189 = 1.51 GB (45 s), 190 = 1.02 GB (35 s); probes
  stayed green. `.188` deliberately NOT backed up (large, replaceable metrics/log history; config is in git).
- `reference/vm_standard.md` § 0 gains row 7 (patching + backup for every new VM) so this cannot be missed again.
- Remaining (Andrew's call): TOTP for andrew · oauth2-proxy in front of prometheus./alerts. · Tailscale split DNS · `sso.` A record
  into Terraform · single physical host (accepted for a lab).

## ✅ Portainer CE (Dec 11, ~10:50–11:20 PM)
🙋 *"Can we add all the other containers to Rancher?"* — Rancher 2.x manages Kubernetes only (no plain Docker, no Swarm); the CKA
cluster and `.186` are rule-protected. Andrew chose **Portainer CE**, server on `.180`, as a viewing / inspecting tool.
- **Server** `portainer/portainer-ce:2.45.5` on vm-docker-qa-1 `.180:9443` (`/opt/portainer`, local socket = environment
  "vm-docker-qa-1 (.180)"); site **`https://portainer.gothamtechnologies.com`** (edge, insecure backend), probe `edge-portainer`,
  portal card. Login = **Keycloak OAuth** (client `portainer`); local `admin` (`PORTAINER_ADMIN_PASSWORD` in PASSWORDS.md, Portainer
  needs ≥ 12 chars) kept as break-glass. CE has no group→role mapping → `deploy.sh` promotes `andrew` to administrator once he exists.
- **Agents** `portainer/agent:2.45.5` on `.183 .188 .189 .190` (`/opt/portainer-agent`) + **Swarm** stack `portainer-agent`
  (global, host-mode 9001; environment "docker-swarm (.191-.193)" → `tcp://192.168.1.191:9001`). Shared `AGENT_SECRET` generated on
  `.180`, piped to the agents. **`portainer-agent-guard.service`** on every agent host: `DOCKER-USER` drop of port 9001 unless
  `--ctorigsrc 192.168.1.180` (a plain `! -s` rule also dropped the agent's replies — first attempt timed out from .180 too).
  Proven: `.180` → 204; `.188` and `.195` → refused.
- **⛔ `.184` excluded** (Andrew's choice after the risk explanation). `.181/.182/.185` run only our agents (GitLab and Jenkins are
  not containerised; `.182` CI jobs are short-lived containers) — not added.
- Proven: all 6 environments UP (containers 9 / 4 / 11 / 6 / 5 / 16; Swarm services: capricorn ×4 + the agent); SSO login → andrew,
  promoted to admin; re-run of `deploy.sh` = all `ok`. Bugs fixed on the way: secret-exists test without sudo (regenerated each run),
  an apostrophe inside the quoted unit text.
- Checklist `reference/vm_standard.md` row 5b: every new Docker host → `AGENTS=()` in `portainer/deploy.sh`.

## ✅ Portainer fully wired + full audit + SERVICE_CONNECTOR (Dec 11, ~11:15 PM–midnight)
- Portainer: direct probe `portainer-ui` (probe_http_insecure) + `edge-portainer`; Grafana Platform dashboard (renamed
  "Platform — SSO, DNS, edge, Portainer") gains a Portainer row (UI, server, agents running via cAdvisor = 7, memory);
  OSD dashboard #14 "Portainer (server .180 + agents)"; portal card. Portainer CE has no /metrics (404).
- **`tools/lab_audit.py`** (read-only): running VMs vs node/cadvisor/fluentbit targets, refresh.sh, vzdump jobs (vm-ephemeral =
  rebuildable by Phase 19 design), Portainer environments, every container seen by cAdvisor, logs since Fluent Bit start reaching
  OpenSearch, every site with probe + portal card, failing probes, firing alerts; KNOWN = recorded decisions with reasons.
  **Result Dec 11: GAPS none, DECIDE none** (19 VMs, ~70 containers, 37 probes). "No logs in 24 h" flags were quiet containers
  or lines written before the shipper started (Fluent Bit ships new lines only).
- **`SERVICE_CONNECTOR`** (repo root action file): hard stops → intake → 15 steps (host, DNS, edge name, SSO, Prometheus,
  Grafana, OpenSearch, splash, Portainer/Rancher, patching, backups, health, secrets, docs, prove) → report table → removal list.
  `reference/vm_standard.md` § 0 now points to it; MEMORY.md rule + INDEX row.

## ✅ Telegram alerting improved (Dec 11, ~11:45 PM)
Already wired since Part A: 13 critical rules → Telegram + email (PROD endpoints/containers, DnsDown, TLS < 3 d, HostDown,
disk < 5 %, CPU 95 °C, PVE guest down, ZFS, NVMe, NAS full); 31 warnings → email. Added (Andrew chose 1, 2, 3, 5):
- **Readable messages** `stack/alertmanager/telegram.tmpl` (🔴 critical / 🟠 warning / ℹ️ notice / ✅ resolved, alert + host,
  summary HTML-escaped, since/resolved time in EST via `/etc/localtime` mount, links: Grafana Alerts dashboard + one-click
  silence). Alertmanager `--web.external-url=https://alerts.gothamtechnologies.com/`.
- **BackupStale** (critical, newest backup > 36 h, `for 30m`) + BackupMetricsStale (warning) — `pve-host/backup-textfile.sh` +
  timer (30 min) on .150 writes `lab_backup_last_success_timestamp_seconds{vmid,name,job,storage}` from `pvesm list` of every
  enabled job (also in `install-pve-host-exporters.sh` § 2b). First values: 181/183/185 = 21 h, 189/190 = 1 h.
- **PveHostRebooted** (severity notice) → route → receiver `telegram-notice` (Telegram only, no resolved).
- Rules `37-backups-notices.yml` + 2 promtool cases (sparse 30-min test samples never stay true — series go stale after 5 min).
- Live test: synthetic critical + notice → `alertmanager_notifications_total{integration="telegram"}` 2, failed 0.
- 🙋 Andrew: connect healthchecks.io → Telegram (Integrations → Telegram) so the dead-man alert also reaches the channel.

## Things I Know (Andrew)
*(for Andrew to add)*

---

## DEMOTED VERBATIM FROM `phases/current_phase.md` — Dec 31, 2026 (`MAKE_MEMORIES` pass 19)

Session handoff for the day Phases 22 and 23 were built (the phase 22 detail is in `phase22`). ⚠️ SPENT since: the F1 root cause was found and fixed Dec 31, 2026 (`reference/patching.md`); the items open for Andrew are carried in RESUME HERE.

## 📘 SESSION Dec 11, 2026 — Phase 22 monitoring built + Phase 23 (alerting on, lab DNS/edge, Keycloak SSO, Portainer)

🙋 *"Let's start phase22_prom-graf_monitoring … standard and best-practices monitoring and alerting … community dashboards …
integrate email and text alerts but don't enable."* **Not a Phase 18 session** — RESUME HERE's Phase 18 next step is unchanged.

### ✅ Done
1. **Startup:** clean tree, `origin` 0/0, GitLab snapshot `main @ 8d879ca`; pools 3/11/4 % ONLINE.
2. **Read-only audit** of `.150` + all 16 VMs + `.195` → `inventory_raw/pve_audit_2026.12/` (now **gitignored**, GitLab-only).
   Found **F1 Traefik on `.184` DOWN 67 h** (Dec 8 `refresh.sh` docker upgrade + reboot; `unless-stopped` did not bring it back) →
   restarted at Andrew's call 15:40, LAN 200s re-proven; F2 `.183` disk 91 %; F3 NAS 70 %; F5 no Docker `log-opts` anywhere.
3. **Plan** (`phase22` §1–§10) → 10 questions answered (§8) → **"Go ahead"**. Andrew chose **OpenSearch over Loki** for logs and
   **PULL** for `.184`'s logs (DMZ kept: `.184` never connects out).
4. **Built** `vm-monitoring-1` VMID 188 `.188` + 75 scrape targets, 27 probes (all green 17:50), 41 rules (unit-tested), 9 dashboards, OpenSearch +
   Fluent Bit on 10 hosts + the `.184` rrsync pull, portal `monitor.gothamtechnologies.com`, Alerts — investigate dashboard.
   Every firewall change (`host.fw`, `181.fw`, `184.fw` ×2) under a 5-min auto-rollback, cancelled only after lockout checks.
   Live controls: `.183` disk alert fired for real; `HostDown` drill on `.182` fired + resolved.
5. Committed `1c59502` + pushed both (GitLab `85f9596` first). Logins later set to `admin`/shared password on Grafana, OpenSearch,
   Rancher at Andrew's choice (`phase22` → Logins; old ones 401). One **STOP** mid-change — the interrupted command was empty, nothing ran.
6. **Retention audit + build (18:00–18:30, Andrew: "90 days of logs, 30 days of images")** → `phase22` § RETENTION; `.183` resolved.
7. **12 OpenSearch log dashboards** (18:35–19:00) + PVE host logs (native Fluent Bit, held) + GitLab app logs + level detection → `phase22` § OPENSEARCH DASHBOARDS.
8. **Phase 23** (19:15–23:58, "$100 of tokens until midnight") → everything in `phase23` (sections A, B, B REVISED, C, lab sites,
   vm-edge-1, review gaps, Portainer, audit + SERVICE_CONNECTOR, Telegram). Course corrections Andrew drove, each now a rule in
   `MEMORY.md`: dns2 on the paused `.195` (removed); `*.lab` names (replaced by plain names + edge proxy); DNS on the monitoring VM
   and the proxy on the SSO VM (moved to vm-edge-1); new VMs missing from `refresh.sh` and backups (fixed + checklist).
   Commits `7776341` → `d8827b8` → `1f8add1` → `edd2a0b` → `863c48b` → `8e2dc9e` (+ this pass), both remotes, GitLab first.

### 🚨 Found (beyond F1–F3) — full list F8–F16 in `phase22`
- **F16 router DNS drops public→private-IP answers** (`MEMORY.md` §4). F13 OpenSearch demo users with public passwords (deleted,
  `kibanaserver` rotated). F14 first writer role could READ (fixed to write-only, 403 proven). F10 `.184` runs `traefik:latest` = 3.6.7.
- F12: `gitlab-runner list` printed the runner `glrt-` token into the transcript (no file) — rotate if wanted.
- ⭐ F1 generalises: **rebooted ≠ healthy** (`MEMORY.md` §5); F11 bind mounts pin inodes (`MEMORY.md` §5).

### 🔲 Open — for Andrew
- F1 root cause / pin Traefik (`refresh.sh` service check ✅, `.150` logs ✅, `.187` = no k8s logs by decision, alerting ✅, dead-man ✅).
- Phase 23 open items for Andrew → RESUME HERE (Phase 23 bullet). Router DNS problem solved by the lab DNS `.190` (F16/F18).

