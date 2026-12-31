# Phase 7: Local WWW/Production Server

**Status:** ✅ COMPLETE (January 22, 2026 - 8:45 PM EST)  
**Last verified against live box:** June 18, 2026 — Capricorn compose re-synced from vm-www-1 (see drift note below)  
**Depends On:** Phase 5 (CI/CD Pipelines), Phase 6 (SonarQube)  
**Goal:** Replace expensive GCP hosting with local production server, maintain GCP for interview demos only

---

## 🍷 DIONYSUS — second PROD app on vm-www-1 (live Nov 27, 2026; measured that day)

Dionysus is an APPLICATION owned by its own project (`../dionysus`, GitLab `production/dionysus`, never GitHub).
Only the infra facts live here — app code, compose content and data belong to that repo.

- **URL:** https://dionysus.gothamtechnologies.com — Route53 `dionysus` CNAME `bullpup.ddns.net` (added Nov 16, TTL 300),
  same router forward as `cap`/`www`. Let's Encrypt cert issued by Traefik's `letsencrypt` resolver Nov 27 (HTTP-01).
- **Containers:** `dionysus-frontend-prod` (nginx + SPA, proxies `/api` to the backend) and `dionysus-backend-prod`
  (FastAPI, SQLite in volume `dionysus-prod_data`). Compose project `dionysus-prod`.
- **Location is NOT `/opt`:** `~agamache/dionysus/docker-compose.yml` + `.env` (REGISTRY, IMAGE_TAG), both written by CI.
- **Networks:** only the frontend joins `web`; the backend sits on `dionysus-prod_internal` alone. Traefik does NOT join
  `dionysus-prod_internal` (it does not need to — the router targets the frontend on `web`, `traefik.docker.network=web`).
- **Router:** `dionysus@docker`, `Host(dionysus.gothamtechnologies.com)` only. `Host(192.168.1.184)` / `Host(localhost)` stay Capricorn's.
- **Deploy:** `deploy_prod_local` job, MANUAL on `production`. PUSH model — runner `.182` pulls, then
  `docker save | ssh .184 docker load`; `.184` still never contacts the registry. QA is `.180:5101` (frontend) / `:5102` (API).
- **Real client IPs reach the app:** Traefik passes them in `X-Forwarded-For`; the frontend nginx logs it (last field).
  ⚠️ That log is container stdout — it is lost on every redeploy.
- **Traefik access log — ENABLED Nov 27, 2026 12:21 EST** (Andrew's go-ahead). Before that there was NONE and Traefik logged
  at `DEBUG` into unrotated `json-file`, so **no visitor history exists before that minute**. Changes (backups beside each
  file as `*.bak-20261127`):
  - `/opt/traefik/traefik.yml`: `log.level` DEBUG → INFO; `accessLog` JSON to `/var/log/traefik/access.log`; request headers
    dropped by default, only `User-Agent`, `Referer`, `X-Forwarded-For` kept (no cookies / Authorization in the log).
  - `/opt/traefik/docker-compose.yml`: bind `/var/log/traefik`; container log rotation `max-size 10m`, `max-file 3`.
  - `/etc/logrotate.d/traefik`: daily, `rotate 400`, compress, `dateext`; postrotate sends `USR1` (Traefik reopens the file) via `docker exec traefik kill -USR1 1` (since Dec 31, 2026; never `docker kill`, see `reference/patching.md`).
  - Recreated with `docker compose up -d --pull never` (same image `ebe7d3fc…`, v3.6.7): back in **2.2 s**; cap/www/dionysus
    200 before and after; networks unchanged.
  - ✅ **`ClientHost` is the real source IP** (Docker DNAT keeps it): a request from `.195` via the public name logged as the home
    WAN IP `108.6.178.182` (router hairpin) — so Andrew's own LAN visits show as that IP. `127.0.0.1` tests log as a `172.19.0.1` gateway.
  - 🔲 `logrotate` not yet observed rotating (first run tonight); `logrotate -d` parsed clean.
- **Firewall is stricter than the Jan 22 table below** — live `/etc/pve/firewall/184.fw` (Nov 27): IN only 80/443 public,
  SSH only from `.182`/`.195`/`.150`, ICMP from LAN; OUT drops all RFC1918 except the gateway. `:8080` (Traefik dashboard)
  is unreachable even from the LAN. Source of truth: `phase12_network_segmentation.md`.
- **Traefik v3.6.7 → v3.8.3, Dec 31, 2026 11:50 EST** (3 CVE fixes; tag now PINNED in `/opt/traefik/docker-compose.yml`, was `latest`). Tested first
  as a canary beside live (loopback ports, COPY of `acme.json`, same docker labels): 24 requests + 2 API calls identical in status, headers and body; 15 routers,
  certs and metric names identical; only a new `TLSCurve` access-log field. Swap: sites back in **3.6 s**; `acme.json` unchanged. New start-up
  WRNs (`aliasHeadersStrategy`, post-quantum) are advice, not errors. 🔲 First cert renewal under v3.8.3 is due ~Jan 19 (certs end Feb 18/25).
  **Rollback:** in `/opt/traefik` restore `docker-compose.yml.bak-20261231-v367` with image `traefik:v3.6.7`, `docker compose up -d` (local copy
  `traefik:rollback-3.6.7` until the weekly prune); `acme.json.bak-20261231-v367` beside it. **Next update:** bump the tag, canary, `up -d`.
- Box on Nov 27: Traefik v3.6.7 (`traefik:latest`), 7.7 GiB RAM with 5.6 GiB available, `/` 62 % (18 GB free).
- 🧠 **"184 at 90 % memory" in Proxmox is NOT pressure** (checked Nov 27, 2:24 PM, after Matomo + the 6.0 upgrade): PVE's
  `mem` = total − free, so it counts the guest's page cache. Inside: programs 2.3 GB; `MemAvailable` 5.85 GB (72 %);
  `Inactive(file)` 4.75 GB of cold cache; PSI memory `avg10/60/300 = 0.00`; `oom_kill 0` in every journal; `pswpin 0`,
  `pswpout 92` pages in ~14 days; no container memory limits. Cache is DROPPED under demand, not swapped. +4 GB declined.
  Real signals to watch: `MemAvailable` falling, PSI `some` > 0, `pswpin` climbing, any `oom-kill` in `journalctl -k`.
- **Matomo (Phase 21, Nov 27):** `/opt/matomo` (containers `matomo`, `matomo-db`). Traefik gained entrypoint **`lan` :8443**
  (port published; `184.fw` allows it from `192.168.1.0/24` only; router does NOT forward it) — UI at
  `https://192.168.1.184:8443`. Tracker paths `/s/a.js` + `/s/a.php` on the `dionysus` and `cap` hosts route to Matomo
  (router `matomo-track`, priority 1000). The obsolete `version:` line was dropped from Traefik's compose the same day.
  Second Traefik backups: `*.bak-20261127b`. Full record: `phase21_www_analytics_matomo.md`.

---

## 🎉 IMPLEMENTATION COMPLETE - January 22, 2026

**Live URLs:**
- ✅ https://cap.gothamtechnologies.com (Capricorn PROD)
- ✅ https://www.gothamtechnologies.com (Splash page)
- ✅ https://192.168.1.184 (Direct IP access, internal network)
- ✅ https://dionysus.gothamtechnologies.com (Dionysus PROD — added Nov 27, 2026; see DIONYSUS above)

**Duration:** 5:30 PM - 8:45 PM EST (~3 hours including troubleshooting)

---

## FINAL CONFIGURATION DETAILS

### VM Specifications (vm-www-1)

```
VMID: 184
Name: vm-www-1
IP: 192.168.1.184 (static)
RAM: 8 GB (not 4 GB as planned - needed more for Desktop + services)
CPU: 8 cores (host type)
Disk: 50 GB on vm-critical (mirrored ZFS)
OS: Ubuntu 24.04 Desktop (not Server - user preference)
Network: vmbr0 with firewall=1
Auto-start: Yes
```

**Proxmox Create Command Used:**
```bash
qm create 184 --name vm-www-1 --memory 8192 --cores 8 --cpu host --numa 0 \
  --onboot 1 --scsihw virtio-scsi-single --net0 virtio,bridge=vmbr0,firewall=1 \
  --scsi0 vm-critical:0,iothread=1,discard=on,cache=none,aio=native,size=50G
```

### Network Architecture (CRITICAL - READ THIS!)

**🚨 KEY LEARNING: Traefik MUST be on ALL networks to route traffic!**

Phase 7 uses a **multi-network Docker architecture** for security:

```
┌─────────────────────────────────────────────────────────────────┐
│  web network (172.18.0.0/16) - Public-facing                    │
│  ├── traefik (172.18.0.5)          ← Entry point for traffic   │
│  ├── splash (172.18.0.2)           ← www.gothamtechnologies.com│
│  ├── capricorn-frontend (172.18.0.4) ← cap.gothamtechnologies  │
│  └── capricorn-backend (172.18.0.3)                            │
└─────────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────────┐
│  capricorn_capricorn-network (172.19.0.0/16) - Internal        │
│  ├── traefik (172.19.0.6)          ← MUST join to reach below │
│  ├── capricorn-frontend (172.19.0.5)                           │
│  ├── capricorn-backend (172.19.0.4)                            │
│  ├── postgres (172.19.0.3)         ← NOT on web (isolated)    │
│  └── redis (172.19.0.2)            ← NOT on web (isolated)    │
└─────────────────────────────────────────────────────────────────┘
```

**Why This Matters:**
- Frontend/backend need to talk to postgres/redis (on capricorn network)
- Traefik needs to forward traffic to frontend/backend (must reach capricorn network)
- Postgres/redis should NOT be exposed to public web network (security)
- **Solution:** Traefik joins BOTH networks, databases stay isolated

**Container Network Membership:**
| Container | web network | capricorn network | Reason |
|-----------|-------------|-------------------|--------|
| traefik | ✅ | ✅ | Bridges public→private |
| splash | ✅ | ❌ | Simple nginx, no DB |
| capricorn-frontend | ✅ | ✅ | Receives traffic + talks to backend |
| capricorn-backend | ✅ | ✅ | Receives API calls + talks to DB |
| postgres | ❌ | ✅ | Internal only (security) |
| redis | ❌ | ✅ | Internal only (security) |

### Traefik Configuration

**Location:** `/opt/traefik/`

**Files Created:**
1. `docker-compose.yml`
2. `traefik.yml`
3. `acme.json` (Let's Encrypt certificates, auto-created)

**docker-compose.yml (FINAL VERSION):**
```yaml
version: '3.8'

services:
  traefik:
    image: traefik:latest
    container_name: traefik
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
      - "8080:8080"  # API/dashboard for debugging
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock:ro
      - ./traefik.yml:/traefik.yml:ro
      - ./acme.json:/acme.json
    networks:
      - web
      - capricorn_capricorn-network  # ← CRITICAL: Added after troubleshooting!

networks:
  web:
    external: true
  capricorn_capricorn-network:
    external: true
```

**traefik.yml (with DEBUG logging):**
```yaml
log:
  level: DEBUG  # Helpful for troubleshooting

api:
  dashboard: true
  insecure: true  # Dashboard at :8080/dashboard/ for debugging

entryPoints:
  web:
    address: ":80"
    http:
      redirections:
        entryPoint:
          to: websecure
          scheme: https
  websecure:
    address: ":443"

certificatesResolvers:
  letsencrypt:
    acme:
      email: andrew.gamache@gmail.com
      storage: /acme.json
      httpChallenge:
        entryPoint: web

providers:
  docker:
    exposedByDefault: false
```

**Commands to Deploy Traefik:**
```bash
cd /opt/traefik
touch acme.json && chmod 600 acme.json
docker network create web
sudo docker compose up -d
```

### Splash Page Configuration

**Location:** `/opt/splash/`

**docker-compose.yml:**
```yaml
version: '3.8'

services:
  splash:
    image: nginx:alpine
    container_name: splash
    restart: unless-stopped
    volumes:
      - ./html:/usr/share/nginx/html:ro
    labels:
      - "traefik.enable=true"
      - "traefik.http.routers.splash.rule=Host(`www.gothamtechnologies.com`)"
      - "traefik.http.routers.splash.entrypoints=websecure"
      - "traefik.http.routers.splash.tls.certresolver=letsencrypt"
      - "traefik.http.services.splash.loadbalancer.server.port=80"
    networks:
      - web

networks:
  web:
    external: true
```

**html/index.html:** Simple gradient landing page with "GOTHAM TECHNOLOGIES" branding

### Capricorn PROD Configuration

**Location:** `/opt/capricorn/`

**Files Created:**
1. `docker-compose.yml` (based on qa.deploy.yml, adapted for Traefik)
2. `database/` (copied from local workstation - SQL init scripts)

**docker-compose.yml — READ-ONLY REFERENCE SNAPSHOT (captured from vm-www-1, June 18, 2026):**

> 📌 **Scope:** This compose file is part of the **Capricorn application project**, NOT this repo.
> `home-lab-setup` only owns the *infrastructure* (the VM, Docker engine, the Traefik ingress that
> fronts it). The snapshot below is included for convenience/recovery context only — the canonical
> source and any image/DB decisions live in the Capricorn project. Don't "fix" or reconcile it here.
>
> ⚠️ The real DB password is REDACTED below as `<DB_PW: see PASSWORDS.md>`. This phase file is
> tracked and pushed to PUBLIC GitHub — NEVER paste the actual password here.

```yaml
version: '3.8'

services:
  frontend:
    image: gitlab.gothamtechnologies.com:5050/production/capricorn/frontend:latest
    container_name: capricorn-frontend-prod
    restart: unless-stopped
    environment:
      - VITE_API_URL=/api
    labels:
      - "traefik.enable=true"
      # Hostname routing
      - "traefik.http.routers.capricorn.rule=Host(`cap.gothamtechnologies.com`)"
      - "traefik.http.routers.capricorn.entrypoints=websecure"
      - "traefik.http.routers.capricorn.tls.certresolver=letsencrypt"
      - "traefik.http.services.capricorn.loadbalancer.server.port=80"
      # IP routing
      - "traefik.http.routers.capricorn-ip.rule=Host(`192.168.1.184`)"
      - "traefik.http.routers.capricorn-ip.entrypoints=websecure"
      - "traefik.http.routers.capricorn-ip.tls=true"
      # Localhost routing
      - "traefik.http.routers.capricorn-localhost.rule=Host(`localhost`)"
      - "traefik.http.routers.capricorn-localhost.entrypoints=websecure"
      - "traefik.http.routers.capricorn-localhost.tls=true"
    networks:
      - web
      - capricorn-network
    depends_on:
      - backend

  backend:
    image: gitlab.gothamtechnologies.com:5050/production/capricorn/backend:latest
    container_name: capricorn-backend-prod
    restart: unless-stopped
    environment:
      - DATABASE_URL=postgresql://capricorn:<DB_PW: see PASSWORDS.md>@postgres:5432/capricorn_prod
      - REDIS_URL=redis://redis:6379/0
      - PYTHONUNBUFFERED=1
      - DEBUG=false
    labels:
      - "traefik.enable=true"
      # Hostname API routing
      - "traefik.http.routers.capricorn-api.rule=Host(`cap.gothamtechnologies.com`) && PathPrefix(`/api`)"
      - "traefik.http.routers.capricorn-api.entrypoints=websecure"
      - "traefik.http.routers.capricorn-api.tls.certresolver=letsencrypt"
      - "traefik.http.services.capricorn-api.loadbalancer.server.port=8000"
      # IP API routing
      - "traefik.http.routers.capricorn-api-ip.rule=Host(`192.168.1.184`) && PathPrefix(`/api`)"
      - "traefik.http.routers.capricorn-api-ip.entrypoints=websecure"
      - "traefik.http.routers.capricorn-api-ip.tls=true"
      # Localhost API routing
      - "traefik.http.routers.capricorn-api-localhost.rule=Host(`localhost`) && PathPrefix(`/api`)"
      - "traefik.http.routers.capricorn-api-localhost.entrypoints=websecure"
      - "traefik.http.routers.capricorn-api-localhost.tls=true"
    networks:
      - web
      - capricorn-network
    depends_on:
      - postgres
      - redis

  postgres:
    image: postgres:15.5-alpine
    container_name: capricorn-postgres-prod
    restart: unless-stopped
    environment:
      - POSTGRES_USER=capricorn
      - POSTGRES_PASSWORD=<DB_PW: see PASSWORDS.md>
      - POSTGRES_DB=capricorn_prod
    volumes:
      - postgres_data_prod:/var/lib/postgresql/data
      - ./database/init:/docker-entrypoint-initdb.d:ro
    networks:
      - capricorn-network

  redis:
    image: redis:7.2.4-alpine
    container_name: capricorn-redis-prod
    restart: unless-stopped
    volumes:
      - redis_data_prod:/data
    networks:
      - capricorn-network

networks:
  web:
    external: true
  capricorn-network:
    driver: bridge

volumes:
  postgres_data_prod:
  redis_data_prod:
```

> Note (observed June 18, 2026): the *running* postgres container used a custom registry image
> `…/production/capricorn/postgres:latest` rather than the `postgres:15.5-alpine` in this file.
> That's an **application-project concern** (Capricorn owns image choices), not an infra issue —
> recorded here only as an observation, nothing to reconcile in this repo.

**Infra-relevant facts (what this repo cares about):**
- vm-www-1 (.184) runs Docker; Traefik is the ingress on 80/443 with Let's Encrypt certs.
- It fronts two app stacks: the Capricorn PROD containers and the static splash site.
- Routing exposed: `cap.gothamtechnologies.com`, `192.168.1.184`, and `localhost` (+ `/api` paths).
- Everything inside the Capricorn containers (images, DB, app config) is owned by the Capricorn project.

**Deployment Command:**
```bash
cd /opt/capricorn
# Copy database init scripts first
scp -r /local/path/capricorn/database agamache@192.168.1.184:/opt/capricorn/
# Deploy
sudo docker compose up -d
```

### Proxmox Firewall Configuration

**VM Firewall:** ENABLED on vm-www-1

**Rules Configured (Proxmox Web UI):**

| Direction | Action | Source | Protocol | Dest Port | Comment |
|-----------|--------|--------|----------|-----------|---------|
| IN | ACCEPT | 192.168.1.0/24 | tcp | 22 | SSH (internal only) |
| IN | ACCEPT | (any) | tcp | 80 | HTTP |
| IN | ACCEPT | (any) | tcp | 443 | HTTPS |
| IN | DROP | (any) | (all) | (all) | Default deny |
| OUT | ACCEPT | (any) | (all) | (all) | Allow outbound |

**Security Result:**
- ✅ SSH only from internal LAN (192.168.1.x)
- ✅ HTTP/HTTPS from anywhere (internet)
- ❌ Cannot SSH from internet (blocked)
- ✅ Outbound: apt updates, docker pulls, Let's Encrypt validation

### Router Configuration (Verizon G3100)

**Port Forwarding Rules (configured by Andrew):**

| External Port | Internal IP | Internal Port | Protocol | Description |
|---------------|-------------|---------------|----------|-------------|
| 80 | 192.168.1.184 | 80 | TCP | WWW-HTTP |
| 443 | 192.168.1.184 | 443 | TCP | WWW-HTTPS |

**NO SSH port 22 forwarding** - internal access only!

**Router Access:** http://192.168.1.1 → Advanced → Port Forwarding

### DNS Configuration

**Dynamic DNS:** bullpup.ddns.net (NoIP.com)
- Managed by Verizon G3100 router (no DUC on VM needed)
- Auto-updates when public IP changes
- Points to: 108.6.178.182 (Verizon public IP)

**AWS Route53 (gothamtechnologies.com zone):**

| Name | Type | Value | TTL | Purpose |
|------|------|-------|-----|---------|
| cap | CNAME | bullpup.ddns.net | 300 | Capricorn PROD (local) |
| www | CNAME | bullpup.ddns.net | 300 | Splash page (local) |
| capricorn | A | (GCP IP) | 300 | Interview demos (unchanged) |

**Created by:** Andrew (manual task)

### SSL Certificates (Let's Encrypt)

**Method:** HTTP-01 challenge (automatic via Traefik)
- No AWS credentials needed
- Traefik handles verification via port 80
- Certificates stored in `/opt/traefik/acme.json`
- Auto-renewal every 60 days

**Certificates Issued:**
- ✅ cap.gothamtechnologies.com
- ✅ www.gothamtechnologies.com

**Verification:**
```bash
curl -I https://cap.gothamtechnologies.com
# Server: traefik
# SSL certificate valid (Let's Encrypt)
```

### GitLab CI/CD Pipeline Integration

**File:** `/home/agamache/DevShare/cursor-projects/unified_ui_DEV_PROD_GCP/capricorn/.gitlab-ci.yml`

**New Stage Added:** `deploy_prod`

**New Job:** `deploy_prod_local` (manual trigger on production branch)

```yaml
deploy_prod_local:
  stage: deploy_prod
  image: alpine:latest
  before_script:
    - apk add --no-cache openssh-client
    - eval $(ssh-agent -s)
    - echo "$SSH_PRIVATE_KEY" | tr -d '\r' | ssh-add -
    - mkdir -p ~/.ssh && chmod 700 ~/.ssh
    - ssh-keyscan -H 192.168.1.184 >> ~/.ssh/known_hosts
  script:
    - |
      ssh agamache@192.168.1.184 << 'EOF'
        cd /opt/capricorn
        docker login gitlab.gothamtechnologies.com:5050 -u root -p $CI_REGISTRY_PASSWORD
        docker compose pull
        docker compose up -d
        docker image prune -f
        echo "✅ Deployed to LOCAL PROD: https://cap.gothamtechnologies.com"
      EOF
  only:
    - production
  when: manual
  environment:
    name: production-local
    url: https://cap.gothamtechnologies.com
```

**Also kept:** `deploy_prod_gcp` job for GCP deployment (interviews)

**Result:** Two manual deployment buttons on production branch!

---

## TROUBLESHOOTING HISTORY (Critical Lessons Learned)

### Issue 1: HTTPS Timeout (8:00 PM - 8:45 PM)

**Symptoms:**
- HTTP worked (redirected to HTTPS)
- HTTPS timed out with "Gateway timeout"
- Tested from: workstation, laptop, vm-www-1 itself - ALL failed
- Traefik logs showed: "Creating server URL=http://172.19.0.5:80"

**Root Cause:**
- Capricorn docker-compose created its own network: `capricorn_capricorn-network` (172.19.0.0/16)
- Traefik was only on `web` network (172.18.0.0/16)
- **Traefik couldn't route to containers on different network!**
- Docker created `capricorn_capricorn-network` for postgres/redis isolation

**Debugging Steps:**
1. Checked Traefik logs: showed wrong IPs (172.19.x instead of 172.18.x)
2. Listed Docker networks: found TWO networks
3. Inspected network membership: Traefik not on capricorn network
4. Ran tcpdump: saw TCP handshake complete but no data returned

**Solution:**
```bash
# Connect Traefik to capricorn network
docker network connect capricorn_capricorn-network traefik

# Update docker-compose.yml permanently
cd /opt/traefik
# Edit docker-compose.yml to add:
networks:
  - web
  - capricorn_capricorn-network

# Restart Traefik
sudo docker compose restart
```

**Result:** HTTPS immediately worked! ✅

**Lesson:** Multi-container apps with custom networks require reverse proxy to join ALL networks.

### Issue 2: Database Relation Not Found (Earlier)

**Symptoms:**
- Frontend loaded but showed errors
- Backend logs: `relation "user_profile" does not exist`

**Root Cause:**
- Database initialization scripts not mounted
- Postgres started empty (no tables)

**Solution:**
```bash
# Copy database init scripts from local workstation
scp -r /local/capricorn/database agamache@192.168.1.184:/opt/capricorn/

# Update docker-compose.yml
volumes:
  - ./database/init:/docker-entrypoint-initdb.d:ro

# Recreate containers to force DB init
cd /opt/capricorn
sudo docker compose down -v  # -v removes volumes
sudo docker compose up -d
```

### Issue 3: NAT Hairpinning (Earlier)

**Symptoms:**
- External access worked (phone, VPN)
- Internal access failed (couldn't resolve cap.gothamtechnologies.com from LAN)

**Root Cause:**
- Verizon G3100 router doesn't support NAT loopback/hairpinning
- Internal clients can't reach external IP from inside LAN

**Solution:**
```bash
# Add local DNS override on workstation
echo "192.168.1.184 cap.gothamtechnologies.com" | sudo tee -a /etc/hosts
```

**Alternative:** Could use local DNS server (Pi-hole, unbound) for whole network

### Issue 4: Direct IP Access 404 (Earlier)

**Symptoms:**
- User wanted to type `192.168.1.184` in browser
- Traefik returned 404 (no route matched)

**Root Cause:**
- Traefik routes by hostname only (Host header)
- Browser sends `Host: 192.168.1.184` which didn't match any rules

**Solution:**
- Added IP-based routing labels to docker-compose.yml
- `traefik.http.routers.capricorn-ip.rule=Host(\`192.168.1.184\`)`
- Both frontend and backend routers

**Result:** Can now access via IP directly from internal network

### Issue 5: HTTPS Mixed Content Security Error (Jan 22, 9:00 PM - 9:18 PM)

**Symptoms:**
- Page loaded but all API calls failed silently
- Data import functionality broken
- Browser console showed "Mixed Content" errors
- All dashboard data showed "$0.00" / empty
- Database summary showed loading spinner forever

**Browser Errors:**
```
Mixed Content: The page at 'https://cap.gothamtechnologies.com/' 
was loaded over HTTPS, but requested an insecure resource 
'http://cap.gothamtechnologies.com:5002/api/v1/...'
This request has been blocked; the content must be served over HTTPS.
```

**Root Cause:**
- Frontend JavaScript hardcoded `http://hostname:5002` for API URL
- Worked fine for DEV/QA (served over HTTP)
- **Broken for PROD-Local** (served over HTTPS via Traefik)
- Browser security blocks HTTP requests from HTTPS pages (mixed content)
- Frontend tried to call backend directly on port 5002 instead of using Traefik's `/api` proxy route

**Code Problem:**
```typescript
// frontend/src/config/api.ts (OLD - BROKEN)
if (typeof window !== 'undefined') {
  const dynamicUrl = `http://${window.location.hostname}:5002`;  // ← Hardcoded HTTP!
  return dynamicUrl;
}
```

**Why Environment Variables Didn't Work:**
- Tried setting `VITE_API_URL=/api` in docker-compose.yml
- **Failed** because Vite environment variables are **build-time**, not runtime
- Variables are baked into the JavaScript during `npm build`
- Container environment variables can't change already-built JavaScript

**Solution Considered:**
1. ❌ **Option 1:** Build separate PROD-Local image with different API URL
   - Pro: Quick fix
   - Con: Must maintain 2 build processes forever
   - Con: 2 different images in registry
   - Con: More complex CI/CD pipeline
   - Con: Future updates require managing 2 builds

2. ✅ **Option 2:** Auto-detect protocol in source code (CHOSEN)
   - Pro: ONE code change fixes ALL environments
   - Pro: Single image works for DEV, QA, PROD-Local, PROD-GCP
   - Pro: No ongoing maintenance
   - Pro: Future updates automatically work
   - Pro: Simpler infrastructure

**Solution Implemented:**
```typescript
// frontend/src/config/api.ts (NEW - FIXED)
if (typeof window !== 'undefined') {
  // Auto-detect: HTTPS = Traefik proxy, HTTP = direct port
  if (window.location.protocol === 'https:') {
    const relativeUrl = `${window.location.protocol}//${window.location.host}`;
    console.log('🔒 Using HTTPS with Traefik proxy:', relativeUrl);
    return relativeUrl;  // → https://cap.gothamtechnologies.com/api
  }
  
  // HTTP = direct backend port (DEV/QA)
  const dynamicUrl = `http://${window.location.hostname}:5002`;
  return dynamicUrl;  // → http://192.168.1.180:5002
}
```

**How It Works:**
- **DEV (localhost:5001):** HTTP → uses `http://localhost:5002` (direct) ✅
- **QA (192.168.1.180:5001):** HTTP → uses `http://192.168.1.180:5002` (direct) ✅
- **PROD-Local (cap.gothamtechnologies.com):** HTTPS → uses `https://cap.gothamtechnologies.com/api` (Traefik) ✅
- **PROD-GCP:** Uses `VITE_API_URL` build variable (unchanged) ✅

**Deployment Steps:**
1. Committed fix to `frontend/src/config/api.ts`
2. Pushed to `develop` branch → triggered QA pipeline
3. QA deployment succeeded (verified HTTP still works)
4. Merged `develop` → `production` branch
5. Pushed to GitLab/GitHub → triggered production pipeline
6. Clicked `deploy_prod_local` manual button in GitLab
7. New frontend image pulled to vm-www-1
8. Containers restarted with fixed code

**Testing Results:**
```bash
# Before fix:
Browser Console: "Mixed Content... blocked"
API Calls: ALL FAILED
Data Import: BROKEN

# After fix:
Browser Console: "🔒 Using HTTPS with Traefik proxy: https://cap.gothamtechnologies.com"
API Calls: ALL WORKING
Data Import: WORKING ✅
```

**Impact:**
- ✅ PROD-Local: **FIXED** - All API calls route through Traefik
- ✅ DEV: **UNCHANGED** - Still uses direct port 5002
- ✅ QA: **UNCHANGED** - Still uses direct port 5002  
- ✅ GCP: **UNCHANGED** - Uses build-time VITE_API_URL

**Lesson Learned:**
- **Mixed content security** is strict - HTTP→HTTPS redirect not enough
- **Vite env vars** are build-time, can't be changed at container runtime
- **Protocol auto-detection** is more maintainable than separate builds
- Always test HTTPS deployments early (would have caught this immediately)

**Time to Fix:** ~18 minutes (diagnosis, code change, test, deploy)

**Commit:** `c83fe2f` - "Fix: Auto-detect HTTPS for PROD-Local API routing"

### Issue 6: Localhost Access Not Working on vm-www-1 (Jan 22, 10:00 PM)

**Symptoms:**
- User couldn't access Capricorn from Chrome on vm-www-1 itself using localhost or 192.168.1.184
- External access working fine (cap.gothamtechnologies.com)
- HTTP redirected to HTTPS correctly
- HTTPS connection established but returned 404 or timeout

**Root Cause:**
- Traefik routing rules only configured for `cap.gothamtechnologies.com` and `192.168.1.184` hostnames
- No routing rule matched when `Host: localhost` header sent by browser
- `/etc/hosts` didn't have local domain name entries for trusted certificate access
- Let's Encrypt certificates only valid for domain names, not IP addresses or localhost

**Debugging Steps:**
1. Tested curl from command line: `curl -v http://localhost` → 301 redirect working
2. Tested HTTPS: `curl -vk https://localhost` → Connected but served Traefik default self-signed cert
3. Checked Traefik routing configuration: No `Host(\`localhost\`)` rules found
4. Checked `/etc/hosts`: No domain name entries for local resolution

**Solution Implemented:**
```bash
# Step 1: Add domain names to /etc/hosts for local DNS resolution
echo -e "\n# Local production domains\n127.0.0.1 cap.gothamtechnologies.com\n127.0.0.1 www.gothamtechnologies.com" | sudo tee -a /etc/hosts

# Step 2: Update Capricorn docker-compose.yml with localhost routing
# Frontend labels - added:
- "traefik.http.routers.capricorn-localhost.rule=Host(`localhost`)"
- "traefik.http.routers.capricorn-localhost.entrypoints=websecure"
- "traefik.http.routers.capricorn-localhost.tls=true"

# Backend labels - added:
- "traefik.http.routers.capricorn-api-localhost.rule=Host(`localhost`) && PathPrefix(`/api`)"
- "traefik.http.routers.capricorn-api-localhost.entrypoints=websecure"
- "traefik.http.routers.capricorn-api-localhost.tls=true"

# Step 3: Recreate containers with new routing rules
cd /opt/capricorn
sudo docker compose up -d
```

**Updated /etc/hosts:**
```
127.0.0.1 localhost
127.0.1.1 vm-www-1

# The following lines are desirable for IPv6 capable hosts
::1     ip6-localhost ip6-loopback
fe00::0 ip6-localnet
ff00::0 ip6-mcastprefix
ff02::1 ip6-allnodes
ff02::2 ip6-allrouters

# Local production domains
127.0.0.1 cap.gothamtechnologies.com
127.0.0.1 www.gothamtechnologies.com
```

**Result:**
Three access methods now work from vm-www-1 Chrome browser:
- ✅ **https://localhost** - Works (self-signed cert, browser warning)
- ✅ **https://192.168.1.184** - Works (self-signed cert, browser warning)
- ✅ **https://cap.gothamtechnologies.com** - Works (Let's Encrypt trusted cert, NO warning!)

**Recommended Access Method:**
Use `https://cap.gothamtechnologies.com` from vm-www-1 for trusted certificate without browser warnings.

**Why This Matters:**
- Developers testing locally on vm-www-1 need easy access
- Trusted certificates make debugging easier (no security warnings)
- Multiple access methods provide flexibility for different scenarios

**Certificate Verification:**
```bash
# Localhost - Traefik default self-signed cert
curl -v https://localhost 2>&1 | grep "subject:"
# Output: subject: CN=TRAEFIK DEFAULT CERT

# IP address - Traefik default self-signed cert
curl -v https://192.168.1.184 2>&1 | grep "subject:"
# Output: subject: CN=TRAEFIK DEFAULT CERT

# Domain name - Let's Encrypt trusted cert
curl -v https://cap.gothamtechnologies.com 2>&1 | grep -E "subject:|issuer:"
# Output: subject: CN=cap.gothamtechnologies.com
# Output: issuer: C=US; O=Let's Encrypt; CN=R13
```

**Lesson Learned:**
- Always configure localhost routing rules for services running on the reverse proxy host
- Add domain name entries to `/etc/hosts` for local testing with trusted certificates
- Let's Encrypt certificates only work for registered domain names, not IP addresses or localhost
- Self-signed certificates cause browser warnings but are functional for testing

**Time to Fix:** ~5 minutes

**Files Modified:**
- `/etc/hosts` (added 2 lines)
- `/opt/capricorn/docker-compose.yml` (added 6 Traefik labels)

---

## FINAL TESTING RESULTS

**External Access (from phone on cellular):**
- ✅ https://cap.gothamtechnologies.com → Capricorn loads
- ✅ https://www.gothamtechnologies.com → Splash page loads
- ✅ Valid SSL certificates (Let's Encrypt)
- ✅ HTTP redirects to HTTPS

**Internal Access (from LAN):**
- ✅ https://192.168.1.184 → Capricorn loads
- ✅ https://cap.gothamtechnologies.com → Works (with /etc/hosts entry)
- ⚠️ Certificate warning for IP (expected - cert is for hostname)

**Security Tests:**
- ✅ SSH from internet: Connection refused (blocked by Proxmox firewall)
- ✅ SSH from LAN: Works (192.168.1.0/24 allowed)
- ✅ nmap from external: Only ports 80, 443 open
- ✅ Internal services not exposed (GitLab, SonarQube)

**Performance:**
- ✅ Capricorn responsive (login, navigation)
- ✅ API calls fast (local network, no cloud latency)
- ✅ Database queries instant

---

## COST SAVINGS ACHIEVED

| Item | GCP (Before) | Local (After) | Savings |
|------|--------------|---------------|---------|
| Compute | ~$25-40/mo | $0 | $25-40/mo |
| Egress | ~$5-10/mo | $0 | $5-10/mo |
| Electricity | $0 | ~$2-3/mo | -$2-3/mo |
| **Total** | **~$30-50/mo** | **~$2-3/mo** | **~$30-45/mo** |

**Annual Savings:** ~$360-540 💰

**GCP Still Available:** Manual deploy button for interview demos

---

## COMMANDS REFERENCE

**Start/Stop Services:**
```bash
# Traefik
cd /opt/traefik && sudo docker compose up -d
sudo docker compose logs -f traefik

# Splash Page
cd /opt/splash && sudo docker compose up -d

# Capricorn
cd /opt/capricorn && sudo docker compose up -d
sudo docker compose logs -f frontend backend

# Stop everything
cd /opt/traefik && sudo docker compose down
cd /opt/splash && sudo docker compose down
cd /opt/capricorn && sudo docker compose down
```

**Debugging:**
```bash
# Check networks
docker network ls
docker network inspect web
docker network inspect capricorn_capricorn-network

# Check container IPs
docker ps
docker inspect <container> --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}'

# Traefik dashboard
http://192.168.1.184:8080/dashboard/

# Check certificates
sudo cat /opt/traefik/acme.json | jq .
```

**Restart Entire Stack:**
```bash
# Correct order: stop Traefik last, start Traefik last
cd /opt/capricorn && sudo docker compose down
cd /opt/splash && sudo docker compose down
cd /opt/traefik && sudo docker compose down

cd /opt/splash && sudo docker compose up -d
cd /opt/capricorn && sudo docker compose up -d
cd /opt/traefik && sudo docker compose up -d
```

---

## Overview

Phase 7 creates a local production web server to host:
1. **Capricorn PROD** - The main finance application at `cap.gothamtechnologies.com`
2. **Splash Page** - Company landing page at `www.gothamtechnologies.com`

This eliminates ongoing GCP costs while keeping GCP available for interview demonstrations.

---

## Architecture

### Network Topology

```
Internet
    │
    ▼
[Verizon Router] ──── Port Forward 80,443 ────┐
    │                                          │
    │ (LAN 192.168.1.x)                        ▼
    │                                  ┌───────────────┐
    ├── Proxmox Host (.150)            │  vm-www-1     │
    │   ├── vm-gitlab-1 (.181)         │  .184         │
    │   ├── vm-gitrun-1 (.182)         │               │
    │   ├── vm-sonarqube-1 (.183)      │  ┌─────────┐  │
    │   ├── vm-kubernetes-1 (.180) QA  │  │ Traefik │  │
    │   └── vm-www-1 (.184) ◄──────────┼──│ :80/443 │  │
    │                                  │  └────┬────┘  │
    └── DEV Workstation (.195)         │       │       │
                                       │  ┌────▼────┐  │
                                       │  │Capricorn│  │
                                       │  │ :5001   │  │
                                       │  └─────────┘  │
                                       │  ┌─────────┐  │
                                       │  │ Splash  │  │
                                       │  │ :8080   │  │
                                       │  └─────────┘  │
                                       └───────────────┘
```

### DNS Configuration

| Domain | Record Type | Value | Purpose |
|--------|-------------|-------|---------|
| `cap.gothamtechnologies.com` | CNAME | `bullpup.ddns.net` | Local Capricorn |
| `www.gothamtechnologies.com` | CNAME | `bullpup.ddns.net` | Splash page |
| `capricorn.gothamtechnologies.com` | A | GCP IP (existing) | Interview demos |

### Environment Naming (Final)

| Environment | Location | Branch | URL | Deploy Trigger |
|-------------|----------|--------|-----|----------------|
| **DEV** | Workstation | local | localhost:3000 | Manual (npm run dev) |
| **QA** | .180 | develop | http://192.168.1.180:5001 | Auto on push |
| **PROD-Local** | .184 | production | https://cap.gothamtechnologies.com | Manual button |
| **PROD-GCP** | GCP | production | https://capricorn.gothamtechnologies.com | Manual button |

---

## VM Specification

### vm-www-1

| Setting | Value | Rationale |
|---------|-------|-----------|
| **VMID** | 184 | Sequential after SonarQube |
| **Name** | vm-www-1 | Naming convention |
| **IP** | 192.168.1.184 | Static, sequential |
| **RAM** | 4 GB | Sufficient for Traefik + 2 containers |
| **CPU** | 4 cores | Web serving, SSL termination |
| **Disk** | 50 GB | Container images, logs, certificates |
| **Storage Pool** | vm-critical | Mirrored/redundant for production |
| **OS** | Ubuntu 24.04 LTS Server | Standard |
| **Auto-start** | Yes | Recovery after Proxmox reboot |

### Proxmox Create Command

```bash
qm create 184 \
  --name vm-www-1 \
  --memory 4096 \
  --cores 4 \
  --cpu host \
  --numa 0 \
  --onboot 1 \
  --scsihw virtio-scsi-single \
  --net0 virtio,bridge=vmbr0,firewall=1 \
  --scsi0 vm-critical:0,iothread=1,discard=on,cache=none,aio=native,size=50G
```

---

## Implementation Tasks

### Task 1: Create VM in Proxmox

- [ ] SSH to Proxmox host (192.168.1.150)
- [ ] Run qm create command (above)
- [ ] Attach Ubuntu 24.04 ISO
- [ ] Start VM, complete Ubuntu installation
- [ ] Configure static IP: 192.168.1.184
- [ ] Set hostname: vm-www-1
- [ ] Reboot and verify network connectivity

### Task 2: Run Host Setup Scripts

**From Proxmox console on vm-www-1 (SSH not available yet):**

```bash
# Download, make executable, and run
wget http://192.168.1.195/scripts/host_setup.sh
chmod +x host_setup.sh
./host_setup.sh
```

**Or one-liner:**
```bash
wget http://192.168.1.195/scripts/host_setup.sh && chmod +x host_setup.sh && ./host_setup.sh
```

**Note:** The main script automatically downloads all sub-scripts before running them.

**After reboot:** Run `update` from terminal to apply system updates.

This installs:
- ✅ SSH server
- ✅ Passwordless sudo
- ✅ Docker + Docker Compose
- ✅ Git (configured)
- ✅ NAS mount (~/DevShare)
- ✅ Insecure registry config for GitLab

### Task 3: Configure Proxmox Firewall

**Goal:** Only allow ports 80 and 443 from internet. SSH only from internal network.

On Proxmox Web UI → vm-www-1 → Firewall → Options:
- Enable firewall: Yes

Add rules (Firewall → Add):

| Direction | Action | Source | Protocol | Dest Port | Comment |
|-----------|--------|--------|----------|-----------|---------|
| IN | ACCEPT | 192.168.1.0/24 | tcp | 22 | SSH (internal only) |
| IN | ACCEPT | | tcp | 80 | HTTP (internet) |
| IN | ACCEPT | | tcp | 443 | HTTPS (internet) |
| IN | DROP | | - | - | Default deny |

**Outbound:** Allow all (needed for apt, docker pulls, Let's Encrypt, etc.)

**Note:** SSH is only accessible from internal LAN (192.168.1.x), NOT from the internet.

### Task 4: Install Traefik Reverse Proxy

Traefik handles:
- SSL termination (Let's Encrypt)
- Routing by hostname
- Automatic certificate renewal

**Directory structure:**
```
/opt/traefik/
├── docker-compose.yml
├── traefik.yml
├── acme.json           # Let's Encrypt certificates
└── config/
    └── dynamic.yml     # Route definitions
```

**docker-compose.yml:**
```yaml
version: '3.8'

services:
  traefik:
    image: traefik:v3.0
    container_name: traefik
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock:ro
      - ./traefik.yml:/traefik.yml:ro
      - ./acme.json:/acme.json
    networks:
      - web

networks:
  web:
    external: true
```

**traefik.yml:**
```yaml
api:
  dashboard: false  # No public dashboard

entryPoints:
  web:
    address: ":80"
    http:
      redirections:
        entryPoint:
          to: websecure
          scheme: https
  websecure:
    address: ":443"

certificatesResolvers:
  letsencrypt:
    acme:
      email: andrew.gamache@gmail.com
      storage: /acme.json
      httpChallenge:
        entryPoint: web

providers:
  docker:
    exposedByDefault: false
```

**Note:** Using HTTP-01 challenge - Traefik automatically handles certificate verification via port 80. No AWS credentials needed!

**Create acme.json:**
```bash
touch /opt/traefik/acme.json
chmod 600 /opt/traefik/acme.json
```

**Create Docker network:**
```bash
docker network create web
```

### Task 5: Create Splash Page

Simple landing page for `www.gothamtechnologies.com`.

**Directory:** `/opt/splash/`

**docker-compose.yml:**
```yaml
version: '3.8'

services:
  splash:
    image: nginx:alpine
    container_name: splash
    restart: unless-stopped
    volumes:
      - ./html:/usr/share/nginx/html:ro
    labels:
      - "traefik.enable=true"
      - "traefik.http.routers.splash.rule=Host(`www.gothamtechnologies.com`)"
      - "traefik.http.routers.splash.entrypoints=websecure"
      - "traefik.http.routers.splash.tls.certresolver=letsencrypt"
      - "traefik.http.services.splash.loadbalancer.server.port=80"
    networks:
      - web

networks:
  web:
    external: true
```

**html/index.html:**
```html
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Gotham Technologies</title>
    <style>
        * {
            margin: 0;
            padding: 0;
            box-sizing: border-box;
        }
        body {
            min-height: 100vh;
            display: flex;
            align-items: center;
            justify-content: center;
            background: linear-gradient(135deg, #1a1a2e 0%, #16213e 50%, #0f3460 100%);
            font-family: 'Segoe UI', system-ui, sans-serif;
            color: #fff;
        }
        .container {
            text-align: center;
            padding: 2rem;
        }
        h1 {
            font-size: 3.5rem;
            font-weight: 300;
            letter-spacing: 0.1em;
            margin-bottom: 1rem;
            background: linear-gradient(90deg, #e94560, #ff6b6b);
            -webkit-background-clip: text;
            -webkit-text-fill-color: transparent;
            background-clip: text;
        }
        .tagline {
            font-size: 1.2rem;
            color: #a0a0a0;
            letter-spacing: 0.2em;
            text-transform: uppercase;
        }
        .divider {
            width: 100px;
            height: 2px;
            background: linear-gradient(90deg, transparent, #e94560, transparent);
            margin: 2rem auto;
        }
        .coming-soon {
            font-size: 0.9rem;
            color: #666;
            margin-top: 2rem;
        }
    </style>
</head>
<body>
    <div class="container">
        <h1>GOTHAM TECHNOLOGIES</h1>
        <p class="tagline">Innovation in Progress</p>
        <div class="divider"></div>
        <p class="coming-soon">More coming soon</p>
    </div>
</body>
</html>
```

### Task 6: Configure Capricorn PROD Deployment

**Directory:** `/opt/capricorn/`

**docker-compose.yml:**
```yaml
version: '3.8'

services:
  capricorn-frontend:
    image: gitlab.gothamtechnologies.com:5050/production/capricorn/frontend:latest
    container_name: capricorn-frontend
    restart: unless-stopped
    labels:
      - "traefik.enable=true"
      - "traefik.http.routers.capricorn.rule=Host(`cap.gothamtechnologies.com`)"
      - "traefik.http.routers.capricorn.entrypoints=websecure"
      - "traefik.http.routers.capricorn.tls.certresolver=letsencrypt"
      - "traefik.http.services.capricorn.loadbalancer.server.port=80"
    networks:
      - web

  capricorn-backend:
    image: gitlab.gothamtechnologies.com:5050/production/capricorn/backend:latest
    container_name: capricorn-backend
    restart: unless-stopped
    # Backend exposed via frontend proxy, not directly via Traefik
    networks:
      - web

networks:
  web:
    external: true
```

**Note:** Actual docker-compose will depend on Capricorn's current structure. We'll adapt this during implementation.

### Task 7: Update GitLab CI/CD Pipeline

Add two manual deployment buttons for the `production` branch.

**Updates to Capricorn's .gitlab-ci.yml:**

```yaml
stages:
  - build
  - push
  - scan
  - deploy_qa
  - deploy_prod  # Renamed from deploy_gcp

# ... existing build/push/scan stages ...

# QA Deployment (automatic on develop)
deploy_qa:
  stage: deploy_qa
  # ... existing config ...
  only:
    - develop

# LOCAL PROD Deployment (manual button)
deploy_prod_local:
  stage: deploy_prod
  image: alpine:latest
  before_script:
    - apk add --no-cache openssh-client
    - eval $(ssh-agent -s)
    - echo "$SSH_PRIVATE_KEY" | tr -d '\r' | ssh-add -
    - mkdir -p ~/.ssh
    - chmod 700 ~/.ssh
    - ssh-keyscan -H 192.168.1.184 >> ~/.ssh/known_hosts
  script:
    - |
      ssh agamache@192.168.1.184 << 'EOF'
        cd /opt/capricorn
        docker login gitlab.gothamtechnologies.com:5050 -u root -p $CI_REGISTRY_PASSWORD
        docker-compose pull
        docker-compose up -d
        docker image prune -f
        echo "Deployed to LOCAL PROD: https://cap.gothamtechnologies.com"
      EOF
  only:
    - production
  when: manual
  environment:
    name: production-local
    url: https://cap.gothamtechnologies.com

# GCP PROD Deployment (manual button - existing, for interviews)
deploy_prod_gcp:
  stage: deploy_prod
  image: alpine:latest
  before_script:
    - apk add --no-cache curl bash git
    # ... existing GCP setup ...
  script:
    # ... existing GCP deployment script ...
    - echo "Deployed to GCP PROD: https://capricorn.gothamtechnologies.com"
  only:
    - production
  when: manual
  environment:
    name: production-gcp
    url: https://capricorn.gothamtechnologies.com
```

### Task 8: Configure Verizon G3100 Router Port Forwarding

**Access router:** http://192.168.1.1 (or My Verizon app)

**Port forwarding rules to add:**

| External Port | Internal IP | Internal Port | Protocol | Description |
|---------------|-------------|---------------|----------|-------------|
| 80 | 192.168.1.184 | 80 | TCP | HTTP (redirects to HTTPS) |
| 443 | 192.168.1.184 | 443 | TCP | HTTPS |

**Note:** NO SSH (port 22) forwarding - SSH only accessible from internal network.

**Steps for Verizon G3100:**
1. Open browser to http://192.168.1.1
2. Login with admin password (on router sticker or custom)
3. Click **Advanced** in top menu
4. Click **Port Forwarding** in left sidebar
5. Click **Add Port Forwarding Rule**
6. For HTTP:
   - Description: `WWW-HTTP`
   - Device: Select `192.168.1.184` (or enter manually)
   - External Port: `80`
   - Internal Port: `80`
   - Protocol: `TCP`
   - Click **Add**
7. For HTTPS:
   - Description: `WWW-HTTPS`
   - Device: `192.168.1.184`
   - External Port: `443`
   - Internal Port: `443`
   - Protocol: `TCP`
   - Click **Add**
8. Click **Apply** to save changes

**Verify:** After setup, check https://www.yougetsignal.com/tools/open-ports/ to confirm ports 80/443 are open.

### Task 9: Verify NoIP DDNS (Router-Managed)

**DDNS is handled by the Verizon G3100 router** - no client installation needed on vm-www-1!

**NoIP Hostname:** `bullpup.ddns.net` (existing, already configured on router)

**Verification Steps:**

```bash
# From DEV workstation, verify NoIP hostname resolves to your public IP:
dig bullpup.ddns.net +short

# Get your actual public IP:
curl -s ifconfig.me

# Both should match!
```

**If they don't match:**
1. Login to G3100 router (http://192.168.1.1)
2. Navigate to: Advanced → Dynamic DNS
3. Verify NoIP credentials and hostname are correct
4. Force an update or wait for automatic refresh

**Note:** Router DDNS is preferred because:
- Router is always on and connected
- Knows immediately when IP changes
- No additional software to maintain on VMs

### Task 10: Configure AWS Route53 (MANUAL - Andrew)

**⚠️ MANUAL TASK FOR ANDREW**

**In AWS Console → Route53 → gothamtechnologies.com hosted zone:**

**Add CNAME records:**

| Name | Type | Value | TTL |
|------|------|-------|-----|
| cap | CNAME | bullpup.ddns.net | 300 |
| www | CNAME | bullpup.ddns.net | 300 |

**Keep existing (unchanged):**
| Name | Type | Value | TTL |
|------|------|-------|-----|
| capricorn | A | (GCP IP) | 300 |

**TTL Note:** Using 300 seconds (5 min) for faster propagation during testing. Can increase later.

**Checklist:**
- [ ] Andrew: Create `cap` CNAME → `bullpup.ddns.net`
- [ ] Andrew: Create `www` CNAME → `bullpup.ddns.net`
- [ ] Verify with: `dig cap.gothamtechnologies.com` (should return CNAME to bullpup.ddns.net)

---

## Testing & Validation

### Pre-Deployment Checklist

- [ ] VM created and accessible via SSH (192.168.1.184) from internal network
- [ ] host_setup.sh completed successfully
- [ ] Docker running, can pull from GitLab registry
- [ ] Proxmox firewall rules in place (80, 443 open; SSH internal only)
- [ ] NoIP hostname (bullpup.ddns.net) showing correct public IP (router-managed)
- [ ] **Andrew:** Router port forwarding configured (80, 443 → .184)
- [ ] **Andrew:** Route53 CNAMEs created (cap, www → bullpup.ddns.net)

### SSL Certificate Test

```bash
# On vm-www-1, after Traefik starts
docker logs traefik

# Look for:
# "Certificate obtained successfully" or similar

# Test from external (phone on cellular):
curl -I https://cap.gothamtechnologies.com
curl -I https://www.gothamtechnologies.com
```

### Application Tests

| Test | Expected Result |
|------|-----------------|
| https://www.gothamtechnologies.com | Splash page loads |
| https://cap.gothamtechnologies.com | Capricorn app loads |
| http://cap.gothamtechnologies.com | Redirects to HTTPS |
| Pipeline "Deploy to Local PROD" button | Deploys successfully |
| Pipeline "Deploy to GCP PROD" button | Deploys to GCP (if enabled) |

### Security Tests

```bash
# From external network (phone hotspot or ask friend), verify only web ports open:
nmap -Pn <your-public-ip>   # Should ONLY show 80, 443 (no SSH!)

# Verify can't reach internal services from external:
curl http://192.168.1.181  # GitLab - should timeout/fail
curl http://192.168.1.183:9000  # SonarQube - should timeout/fail

# Verify SSH only works from internal:
# From external: ssh agamache@<your-public-ip> → Should fail/timeout
# From internal: ssh agamache@192.168.1.184 → Should work
```

---

## Rollback Plan

If issues occur:

1. **DNS:** Change Route53 CNAMEs back to GCP IP
2. **Router:** Remove port forwarding rules
3. **VM:** Can be deleted and recreated (stateless, images from registry)

---

## Cost Savings

| Item | GCP Monthly | Local Monthly | Savings |
|------|-------------|---------------|---------|
| Compute (e2-medium or similar) | ~$25-40 | $0 | $25-40 |
| Egress bandwidth | ~$5-10 | $0 | $5-10 |
| **Total** | **~$30-50** | **~$2-3 electricity** | **~$30-45/month** |

**Annual savings:** ~$360-540

---

## Decisions Made

| Question | Answer | Date |
|----------|--------|------|
| NoIP hostname | bullpup.ddns.net | Jan 22, 2026 |
| NoIP DDNS updates | Router-managed (G3100), no VM client needed | Jan 22, 2026 |
| Route53 configuration | Manual task for Andrew | Jan 22, 2026 |
| Router model | Verizon G3100 | Jan 22, 2026 |
| SSH from WAN | NO - internal only | Jan 22, 2026 |
| Let's Encrypt method | HTTP-01 (no AWS creds needed) | Jan 22, 2026 |

## Outstanding Questions

None - all questions resolved! Ready for implementation.

---

## Implementation Order

| Step | Task | Who | Status |
|------|------|-----|--------|
| 1 | Create VM in Proxmox | AI | 🔲 |
| 2 | Run host_setup.sh | AI | 🔲 |
| 3 | Configure Proxmox firewall | AI | 🔲 |
| 4 | Install Traefik + create Docker network | AI | 🔲 |
| 5 | Deploy splash page container | AI | 🔲 |
| 6 | Configure Verizon G3100 port forwarding | Andrew | 🔲 |
| 7 | Verify NoIP DDNS (bullpup.ddns.net) | AI | 🔲 |
| 8 | Configure Route53 CNAMEs | Andrew | 🔲 |
| 9 | Test SSL certificates (wait for DNS propagation) | AI | 🔲 |
| 10 | Update GitLab CI/CD pipeline | AI | 🔲 |
| 11 | Copy SSH key from runner to vm-www-1 | AI | 🔲 |
| 12 | Deploy Capricorn via pipeline | AI | 🔲 |
| 13 | Full end-to-end testing | Both | 🔲 |

---

## Related Files

- `/phases/phase5_ci_cd_pipelines.md` - Existing pipeline configuration
- `/phases/phase6_sonarqube.md` - Quality gates
- `/MEMORY.md` - Current infrastructure state
- `/www/scripts/host_setup.sh` - VM setup automation

---

**Phase 7 Planning Complete:** January 22, 2026  
**Ready for:** User review and approval before implementation

---

## Salvage from two `current_phase.md` blocks demoted Aug 24, 2026

Two Phase 7 blocks — *"✅ Phase 7 COMPLETE"* (173 lines) and *"🌐 Phase 7 Implementation … ARCHIVED"*
(60 lines) — were removed from `current_phase.md`. **233 lines, and only the five items below needed
saving**, because this file is the thorough record and already carries every substantive fact: the
`Mixed Content` failure and the `api.ts` protocol auto-detection (6 and 3 mentions here), the
NAT hairpinning fix, the `capricorn_capricorn-network` / `172.19.0.0/16` dual-network Traefik problem
(8 and 9 mentions), `bullpup.ddns.net` with its `108.6.178.182` address, Route53, the G3100 port
forwarding, and the localhost routing labels.

**Commit SHAs that existed in no other file:**

| Commit | What it did |
|---|---|
| `92c389a` | Phase 7 planning — local WWW server to replace GCP hosting |
| `46846d7` | Enhance `setup_desktop.sh`: file-manager preferences + sysbench fix |
| `95f0dda` | Capricorn README → point to `cap.*` as the primary production URL |
| `218110b` | Reworded *"GCP Backup"* → *"GCP Instance"*, available on-demand for public demos |
| `2b64657` | Emphasise `cap.*` as primary, GCP on-demand only; merged to `develop` **and** `production` |

**And one design decision recorded nowhere else:** the pipeline was specified as **two manual
buttons** — *"Deploy to Local PROD"* and *"Deploy to GCP PROD"* — rather than automatic promotion.
⭐ That is the ancestor of the `deploy_prod_local` job, and the reason PROD deployment here is
gated on a human click while QA auto-deploys on a `develop` push.

⚠️ **Method note, because the numbers are counter-intuitive.** A verbatim-line comparison flagged
**86 of block A's lines as having "no home"**, which reads like 86 lines about to be lost. They were
almost entirely *prose describing facts this file states in different words* — the useful residue was
five commit SHAs and one sentence. ⭐ **The line-level check is the right way to find CANDIDATES and
the wrong way to decide; someone has to read them.** Deleting on the strength of that 86 would have
been wrong, and *keeping* 233 lines on the strength of it would have been equally wrong.

---

## COPIED VERBATIM FROM `MEMORY.md` @ `pre-memory-diet` (lines 2386–2540) — Nov 24, 2026 (memory-diet, copy-first) — WWW SERVER (LOCAL PRODUCTION)

## WWW SERVER (LOCAL PRODUCTION)

- **VM:** vm-www-1 @ 192.168.1.184
- **RAM:** 8 GB | **CPU:** 8 cores | **Disk:** 50 GB (vm-critical)
- **OS:** Ubuntu 24.04 Desktop
- **URLs:** 
  - https://cap.gothamtechnologies.com (Capricorn PROD)
  - https://www.gothamtechnologies.com (Splash page)
  - https://192.168.1.184 (Direct IP access from internal network)
- **Reverse Proxy:** Traefik v3 (ports 80/443/8080)
- **SSL:** Let's Encrypt (HTTP-01 challenge, auto-renewal)
- **DDNS:** bullpup.ddns.net (Verizon G3100 router-managed)
- **DNS:** AWS Route53 CNAMEs → bullpup.ddns.net

### Docker Network Architecture

**Key Learning:** Traefik must be on BOTH networks to route traffic correctly!

```
web (172.18.0.0/16) - Public-facing network
├── traefik (172.18.0.5)
├── splash (172.18.0.2)
├── capricorn-frontend (172.18.0.4)
└── capricorn-backend (172.18.0.3)

capricorn_capricorn-network (172.19.0.0/16) - Internal application network
├── traefik (172.19.0.6) ← MUST be here to reach backend services!
├── capricorn-frontend (172.19.0.5)
├── capricorn-backend (172.19.0.4)
├── postgres (172.19.0.3) ← NOT on web network (security)
└── redis (172.19.0.2) ← NOT on web network (security)
```

**Why two networks:**
- `web` network: Public-facing services (Traefik, frontend, splash)
- `capricorn_capricorn-network`: Application services + database isolation
- Traefik bridges both networks to route traffic
- Databases stay isolated from public network (security best practice)

### Traefik Configuration

**Location:** `/opt/traefik/`

**docker-compose.yml:**
```yaml
services:
  traefik:
    image: traefik:latest
    networks:
      - web
      - capricorn_capricorn-network  # ← CRITICAL: Must join both networks!
    ports:
      - "80:80"
      - "443:443"
      - "8080:8080"  # API/dashboard for debugging
```

**traefik.yml:**
- DEBUG logging enabled (helpful for troubleshooting)
- HTTP-01 challenge for Let's Encrypt
- Auto HTTP→HTTPS redirect
- Docker provider with `exposedByDefault: false`

### Capricorn PROD Deployment

**Location:** `/opt/capricorn/`

**Key Features:**
- Images pulled from GitLab Container Registry
- Traefik labels for routing (both hostname and IP)
- Database initialization via mounted SQL scripts
- Persistent volumes for postgres + redis

**Routing:**
- `cap.gothamtechnologies.com` → frontend + backend (/api)
- `192.168.1.184` → frontend + backend (/api) - for internal access

### Security - Proxmox Firewall

**vm-www-1 Firewall Rules:**
- ✅ IN: SSH (22) from 192.168.1.0/24 ONLY
- ✅ IN: HTTP (80) from anywhere
- ✅ IN: HTTPS (443) from anywhere
- ✅ OUT: Allow all (for apt, docker pulls, Let's Encrypt)
- ❌ NO SSH from internet (blocked by source IP filter)

**Router Port Forwarding (Verizon G3100):**
- 80 → 192.168.1.184:80
- 443 → 192.168.1.184:443
- NO port 22 forwarding (SSH internal only)

### Troubleshooting Notes (Jan 22, 2026)

**Problem 1:** HTTPS timeout, but HTTP worked (redirected to HTTPS)

**Root Cause:** Traefik and Capricorn containers on different networks
- Traefik on `web` network (172.18.0.x)
- Capricorn on `capricorn_capricorn-network` (172.19.0.x)
- Traefik logs showed wrong IPs (172.19.0.5 instead of actual container IPs)

**Solution:**
1. Connected Traefik to capricorn network: `docker network connect capricorn_capricorn-network traefik`
2. Updated `/opt/traefik/docker-compose.yml` to include both networks permanently
3. Containers restarted successfully, traffic flowing

**Lesson:** Multi-service applications with their own networks require reverse proxy to join ALL networks!

---

**Problem 2:** Localhost access not working on vm-www-1 itself (10:00 PM)

**Root Cause:** 
- Traefik routing rules only configured for `cap.gothamtechnologies.com` and `192.168.1.184`
- No routing rule for `localhost` hostname
- `/etc/hosts` didn't have domain name entries for local resolution

**Solution:**
1. Added `/etc/hosts` entries for local domain resolution:
   ```
   127.0.0.1 cap.gothamtechnologies.com
   127.0.0.1 www.gothamtechnologies.com
   ```
2. Updated `/opt/capricorn/docker-compose.yml` with localhost routing:
   - Frontend: Added `traefik.http.routers.capricorn-localhost.rule=Host(\`localhost\`)`
   - Backend: Added `traefik.http.routers.capricorn-api-localhost.rule=Host(\`localhost\`) && PathPrefix(\`/api\`)`
3. Restarted containers: `cd /opt/capricorn && sudo docker compose up -d`

**Result:** Now accessible three ways from vm-www-1:
- ✅ https://localhost (self-signed cert, works)
- ✅ https://192.168.1.184 (self-signed cert, works)
- ✅ https://cap.gothamtechnologies.com (Let's Encrypt cert, trusted)

**Lesson:** Always configure localhost routing for services running on the same machine as the reverse proxy!

### GitLab CI/CD Integration

**Pipeline Stages:** build → push → scan → deploy_qa → deploy_prod

**New Deployment Jobs (production branch):**
- `deploy_prod_local` (manual) → vm-www-1 @ 192.168.1.184
- `deploy_prod_gcp` (manual) → Google Cloud Platform (for interviews)

**Deployment Method:**
- SSH to vm-www-1
- Pull latest images from GitLab registry
- `docker compose up -d` in `/opt/capricorn/`

### Cost Savings

- **Before:** GCP hosting ~$30-45/month (~$400/year)
- **After:** Local hosting ~$2-3/month electricity
- **Savings:** ~$400/year 💰

---

---

## COPIED VERBATIM FROM `MEMORY.md` @ `pre-memory-diet` (lines 83–83) — Nov 24, 2026 (memory-diet, copy-first) — PHASE INDEX row: vm-www-1 / Traefik

| **vm-www-1 (.184), Traefik, PROD Capricorn hosting** | `phases/phase7_local_www.md` (1508 ln) | Network architecture is load-bearing and marked CRITICAL in that file; `.184` deliberately **never contacts the registry** (images arrive via `docker load`) |
