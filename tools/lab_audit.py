#!/usr/bin/env python3
"""lab_audit.py — is everything running in the lab actually wired up? (Phase 23, Dec 11 2026)

Run from .195:  python3 tools/lab_audit.py            (whole lab)
                python3 tools/lab_audit.py --host vm-sso-1   (one host)
Final step of SERVICE_CONNECTOR. Read-only: queries Prometheus (via the portal's GET-only proxy), OpenSearch (via ssh .188),
Proxmox (qm list, vzdump jobs), each host's Docker, and the repo (sites.txt, refresh.sh, portal, portainer/deploy.sh).

Exit 1 when there is a GAP (something that should be wired and is not). DECIDE lines are not failures: they are places where
no decision is recorded yet (e.g. a VM in no backup job) — record the decision in KNOWN below, or fix it.
"""
import argparse, json, re, subprocess, sys, urllib.parse, urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
BS = REPO / "proxmox/build-scripts"
PROM = "http://192.168.1.188/api/v1/query?query="
HOSTS = {"vm-docker-qa-1": 180, "vm-gitlab-1": 181, "vm-gitrun-1": 182, "vm-sonarqube-1": 183, "vm-www-1": 184, "vm-jenkins-1": 185,
         "vm-k8-redpanda-1": 186, "vm-k3s-rancher-1": 187, "vm-monitoring-1": 188, "vm-sso-1": 189, "vm-edge-1": 190,
         "docker-swarm-1": 191, "docker-swarm-2": 192, "docker-swarm-3": 193}
# Recorded decisions / designs. A host listed here is NOT reported for that check. Add the reason when you add a host.
KNOWN = {
    "agentless":    {186: "frozen (CURSOR_RULES)", 201: "CKA reset point", 202: "CKA", 203: "CKA", 204: "CKA", 205: "CKA"},
    "no_cadvisor":  {181: "GitLab Omnibus, not containerised (GitLab's own exporters)", 187: "k3s/containerd: rancher-monitoring"},
    "no_fluentbit": {184: "DMZ export mode: pulled by .188 (LogPullStale alert)", 187: "no k8s logs (decision Dec 11 2026)"},
    "not_refreshed": {186: "frozen", 191: "Swarm: patched by hand", 192: "Swarm", 193: "Swarm",
                      201: "CKA", 202: "CKA", 203: "CKA", 204: "CKA", 205: "CKA"},
    "no_backup":    {184: "PROD-local: no backups by decision (July + Nov 27 2026)", 188: "metrics/log history replaceable, config in git (Dec 11 2026)",
                     201: "protected offline set + c03 snapshot (Nov 4 2026)", 202: "CKA", 203: "CKA", 204: "CKA", 205: "CKA", 186: "frozen"},
    "no_portainer": {184: "PROD: deliberately excluded (Dec 11 2026)", 181: "only lab agents run in Docker", 182: "only lab agents + short CI jobs",
                     185: "only lab agents", 187: "Kubernetes -> Rancher"},
}
IGNORE_CONTAINERS = re.compile(r"^(fluent-bit|p22-validate-.*)$")   # Fluent Bit drops its own logs (feedback loop)

gaps, decide, notes = [], [], []
def gap(m): gaps.append(m)
def dec(m): decide.append(m)

def prom(q):
    with urllib.request.urlopen(PROM + urllib.parse.quote(q), timeout=30) as r:
        return json.load(r)["data"]["result"]

def ssh(host, cmd, user="agamache", timeout=90):
    r = subprocess.run(["ssh", "-n", "-o", "BatchMode=yes", "-o", "ConnectTimeout=6", f"{user}@{host}", cmd],
                       capture_output=True, text=True, timeout=timeout)
    return r.stdout

def os_query(body):
    q = json.dumps(body).replace("'", "'\\''")
    out = ssh("192.168.1.188", "P=$(sudo cat /opt/monitoring/secrets/opensearch_admin_password); "
              f"curl -sk -u admin:$P 'https://localhost:9200/logs-*/_search' -H content-type:application/json -d '{q}'")
    return json.loads(out)

def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--host", help="audit one host (name as in HOSTS)"); a = ap.parse_args()
    hosts = {k: v for k, v in HOSTS.items() if not a.host or k == a.host}

    # ── Proxmox: what is running, what is backed up ────────────────────────────────
    qm = [l.split() for l in ssh("192.168.1.150", "qm list", user="root").splitlines()[1:] if l.strip()]
    running = {int(v[0]) for v in qm if v[2] == "running"}
    jobs = ssh("192.168.1.150", "grep -E '^\\s+vmid' /etc/pve/jobs.cfg", user="root")
    backed = {int(x) for x in re.findall(r"\d+", jobs)}
    # Phase 19 rule: "can this project rebuild it from scratch? yes -> vm-ephemeral" => no backup job by design
    disks = ssh("192.168.1.150", "for id in $(qm list | awk 'NR>1{print $1}'); do echo $id $(qm config $id | grep -E '^(scsi|virtio|sata)0:' | cut -d: -f2 | cut -d, -f1); done", user="root")
    ephemeral = {int(l.split()[0]) for l in disks.splitlines() if l.strip().endswith("vm-ephemeral")}
    refresh = {int(x) for x in re.findall(r'"192\.168\.1\.(\d+)"', (BS / "refresh.sh").read_text())}
    portainer = {int(x) for x in re.findall(r"(\d+):[a-z0-9-]+", re.search(r"AGENTS=\(([^)]*)\)", (BS / "portainer/deploy.sh").read_text()).group(1))}
    portainer |= {180, 191, 192, 193}    # server's local socket + the Swarm agent stack

    # ── Prometheus ─────────────────────────────────────────────────────────────────
    up = {}
    for r in prom("up"):
        up.setdefault(r["metric"].get("instance", "?"), {})[r["metric"]["job"]] = r["value"][1]
    probes = {r["metric"]["instance"]: (r["metric"].get("host", ""), r["value"][1]) for r in prom("probe_success")}
    seen = {}
    for r in prom('time() - container_last_seen{name!=""} < 120'):
        seen.setdefault(r["metric"]["instance"], set()).add(r["metric"]["name"])

    print(f"{'host':18} {'run':4} {'node':5} {'cadv':5} {'fbit':5} {'refresh':8} {'backup':7} {'portainer':9}  probes")
    for name, octet in hosts.items():
        if octet not in running:
            print(f"{name:18} off"); continue
        j = up.get(name, {})
        def m(job, key):
            if octet in KNOWN[key]: return "n/a"
            v = j.get(job)
            if v != "1": gap(f"{name}: Prometheus job '{job}' {'DOWN' if v == '0' else 'missing'}")
            return "ok" if v == "1" else ("DOWN" if v == "0" else "MISS")
        node = "n/a" if octet in KNOWN["agentless"] else m("node", "agentless")
        cad = "n/a" if octet in KNOWN["agentless"] else m("cadvisor", "no_cadvisor")
        fb = "n/a" if octet in KNOWN["agentless"] else m("fluentbit", "no_fluentbit")
        rf = "ok" if octet in refresh else ("n/a" if octet in KNOWN["not_refreshed"] else "DECIDE")
        if rf == "DECIDE": dec(f"{name}: not in refresh.sh and no recorded reason (patch by hand?)")
        bk = "ok" if octet in backed else ("n/a" if octet in KNOWN["no_backup"] else ("rebuild" if octet in ephemeral else "DECIDE"))
        if bk == "DECIDE": dec(f"{name}: in no vzdump job and no recorded reason, and not on vm-ephemeral (add to a job, or record why)")
        pt = "ok" if octet in portainer else ("n/a" if octet in KNOWN["no_portainer"] or octet in KNOWN["agentless"] else "DECIDE")
        if pt == "DECIDE": dec(f"{name}: runs Docker but is not a Portainer environment")
        hp = sorted(p for p, (h, v) in probes.items() if h == name)
        print(f"{name:18} {'on':4} {node:5} {cad:5} {fb:5} {rf:8} {bk:7} {pt:9}  {', '.join(hp) or '-'}")

    # ── Containers: seen by cAdvisor? logs reaching OpenSearch? ─────────────────────
    print("\nCONTAINERS")
    for name, octet in hosts.items():
        if octet not in running or octet in KNOWN["agentless"]: continue
        out = ssh(f"192.168.1.{octet}", "command -v docker >/dev/null || exit 0; "
                  "fb=$(sudo docker inspect -f '{{.State.StartedAt}}' fluent-bit 2>/dev/null | cut -c1-19); "
                  "for c in $(sudo docker ps --format '{{.Names}}'); do "
                  "n=0; [ -n \"$fb\" ] && n=$(sudo docker logs --since \"$fb\" --until 10m \"$c\" 2>&1 | wc -l); echo \"$c $n $fb\"; done")
        rows = [l.split() for l in out.splitlines() if l.strip()]
        if not rows: continue
        fbstart = rows[0][2] if len(rows[0]) > 2 else None
        oslog = set()
        if fbstart and octet not in KNOWN["no_fluentbit"] or octet == 184:
            res = os_query({"size": 0, "query": {"bool": {"filter": [{"term": {"host": name}},
                           {"range": {"@timestamp": {"gte": (fbstart or "now-24h") + "Z" if fbstart else "now-24h"}}}]}},
                           "aggs": {"c": {"terms": {"field": "container", "size": 200}}}})
            oslog = {b["key"] for b in res.get("aggregations", {}).get("c", {}).get("buckets", [])}
        miss_c, miss_l = [], []
        for c, n, *_ in rows:
            if IGNORE_CONTAINERS.match(c): continue
            if octet not in KNOWN["no_cadvisor"] and c not in seen.get(name, set()): miss_c.append(c); gap(f"{name}: container {c} not seen by cAdvisor")
            base = c.split(".")[0] if c.count(".") >= 2 else c          # Swarm task -> service name
            if int(n) > 0 and c not in oslog and base not in oslog and octet not in KNOWN["no_fluentbit"]:
                miss_l.append(f"{c} ({n} lines)"); gap(f"{name}: container {c} logged {n} lines since Fluent Bit started, none in OpenSearch")
        print(f"  {name:18} {len(rows):2} running | cAdvisor missing: {miss_c or 'none'} | logs missing: {miss_l or 'none'}")

    # ── Edge sites: probe + portal card for every sites.txt name ───────────────────
    if not a.host:
        print("\nEDGE SITES (edge/sites.txt)")
        portal = (BS / "monitoring/stack/portal/html/index.html").read_text()
        for line in (BS / "edge/sites.txt").read_text().splitlines():
            line = line.split("#", 1)[0].split()
            if not line: continue
            n = line[0]; url = f"https://{n}.gothamtechnologies.com"
            pr = probes.get(f"edge-{n}", ("", None))[1]
            card = url in portal
            if pr != "1": gap(f"site {n}: probe edge-{n} {'failing' if pr else 'missing'}")
            if not card: gap(f"site {n}: no splash-page card links {url} (SERVICE_CONNECTOR step 8)")
            print(f"  {n:12} probe={'ok' if pr == '1' else (pr or 'MISS')}  portal={'ok' if card else 'no'}")
        bad = sorted(p for p, (h, v) in probes.items() if v != "1")
        for p in bad: gap(f"probe {p} failing")
        firing = [r["metric"]["alertname"] + "/" + r["metric"].get("instance", "") for r in prom('ALERTS{alertstate="firing"}')
                  if r["metric"]["alertname"] != "Watchdog"]
        print(f"\nPROBES {len(probes)} (failing: {bad or 'none'}) · FIRING (excl. Watchdog): {firing or 'none'}")

    print("\nGAPS:" + ("".join(f"\n  ✗ {g}" for g in gaps) or " none"))
    print("DECIDE:" + ("".join(f"\n  ? {d}" for d in decide) or " none"))
    return 1 if gaps else 0

if __name__ == "__main__":
    sys.exit(main())
