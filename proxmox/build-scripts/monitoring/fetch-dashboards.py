#!/usr/bin/env python3
"""fetch-dashboards.py — download PINNED grafana.com dashboard revisions into stack/grafana/dashboards/.

Phase 22. Re-run to reproduce the exact files; bump a revision here, never edit by hand in the UI
(the provider has allowUiUpdates: false). Each file is normalised so it works without the import wizard:
  - every datasource reference -> our provisioned Prometheus (uid "prometheus") or Alertmanager
  - __inputs / __requires dropped (they only drive the import wizard)
  - a stable uid, our tags, and a "source" link back to the grafana.com revision
"""
import json, pathlib, re, sys, urllib.request

HERE = pathlib.Path(__file__).resolve().parent
OUT = HERE / "stack" / "grafana" / "dashboards"

# (grafana.com id, revision, folder, file, uid)
PINNED = [
    (1860, 46, "hosts", "node-exporter-full.json", "lab-node-full"),
    (10347, 5, "proxmox", "proxmox-via-prometheus.json", "lab-proxmox"),
    (19792, 6, "containers", "cadvisor.json", "lab-cadvisor"),
    (17346, 9, "services", "traefik.json", "lab-traefik"),
    (13659, 1, "endpoints", "blackbox-http.json", "lab-blackbox"),
    (9578, 4, "meta", "alertmanager.json", "lab-alertmanager"),
    (14981, 2, "services", "coredns.json", "lab-coredns"),             # Phase 23 B
]

# Customisation for THIS lab, found by opening every dashboard on Dec 11 2026 and reading each panel.
# DROP: panels that can never have data here. NOVALUE: panels that are empty only until the event happens.
DROP = {
    "lab-proxmox": [r"^LXC guests"],                       # no LXC containers on this host
    "lab-cadvisor": [r"^container_cpu_cfs_"],             # CFS throttling exists only with CPU limits; none set
}
# DROP_EXPR: individual queries that can never have data (the panel goes too if none are left).
DROP_EXPR = {
    "lab-coredns": [r"dnssec|_do_requests"],              # DNSSEC not enabled in the Corefile
}
# EXPR_SUB: metrics renamed since the dashboard was published. CoreDNS 1.11 moved forward_* to proxy_*{proxy_name}.
_FWD = 'proxy_name="forward",'
EXPR_SUB = {
    "lab-coredns": [
        (r"coredns_forward_requests_total\{", "coredns_proxy_request_duration_seconds_count{" + _FWD),
        (r"coredns_forward_responses_total\{", "coredns_proxy_request_duration_seconds_count{" + _FWD),
        (r"coredns_forward_request_duration_seconds_bucket\{", "coredns_proxy_request_duration_seconds_bucket{" + _FWD),
        (r"coredns_forward_conn_cache_hits_total\{", "coredns_proxy_conn_cache_hits_total{" + _FWD),
    ],
}
NOVALUE = {
    "lab-traefik": {r"^5xx over|^Other codes over|^Requests Size": "none in window"},
    "lab-alertmanager": {r"^Notification|^Received alerts": "none in window"},
}

PROM = {"type": "prometheus", "uid": "prometheus"}
DS_VAR = re.compile(r"^\$\{?(DS_[A-Z0-9_]+|datasource|ds_prometheus|prometheus)\}?$", re.I)


def fix_ds(node):
    """Point every datasource reference at the provisioned Prometheus."""
    if isinstance(node, dict):
        for k, v in list(node.items()):
            if k == "datasource":
                if isinstance(v, str) and (DS_VAR.match(v) or v in ("Prometheus", "prometheus", "default")):
                    node[k] = dict(PROM)
                elif isinstance(v, dict) and (v.get("type") in (None, "prometheus") and
                                              (DS_VAR.match(str(v.get("uid", ""))) or v.get("uid") in (None, "", "prometheus"))):
                    node[k] = dict(PROM)
            else:
                fix_ds(v)
    elif isinstance(node, list):
        for x in node:
            fix_ds(x)


def tailor(panels, uid, log):
    """Apply DROP / NOVALUE to a panel list, recursing into collapsed rows."""
    kept = []
    for pnl in panels:
        title = pnl.get("title", "")
        if any(re.search(rx, title) for rx in DROP.get(uid, [])):
            log.append(f"drop '{title}'")
            continue
        if pnl.get("targets") and (DROP_EXPR.get(uid) or EXPR_SUB.get(uid)):
            tg = [t for t in pnl["targets"] if not any(re.search(rx, t.get("expr", "")) for rx in DROP_EXPR.get(uid, []))]
            if not tg:
                log.append(f"drop '{title}'")
                continue
            for t in tg:
                for rx, rep in EXPR_SUB.get(uid, []):
                    t["expr"] = re.sub(rx, rep, t.get("expr", ""))
            pnl["targets"] = tg
        for rx, text in NOVALUE.get(uid, {}).items():
            if re.search(rx, title):
                pnl.setdefault("fieldConfig", {}).setdefault("defaults", {})["noValue"] = text
                log.append(f"noValue '{title}'")
        if pnl.get("panels"):
            pnl["panels"] = tailor(pnl["panels"], uid, log)
        kept.append(pnl)
    return kept


def main():
    for gid, rev, folder, fname, uid in PINNED:
        url = f"https://grafana.com/api/dashboards/{gid}/revisions/{rev}/download"
        with urllib.request.urlopen(url, timeout=30) as r:
            d = json.load(r)
        d.pop("__inputs", None)
        d.pop("__requires", None)
        d.pop("__elements", None)
        d["id"] = None
        d["uid"] = uid
        fix_ds(d)
        log = []
        d["panels"] = tailor(d.get("panels", []), uid, log)
        # datasource template variables become a fixed choice, not an empty picker
        for v in d.get("templating", {}).get("list", []):
            if v.get("type") == "datasource":
                v["current"] = {"selected": True, "text": "Prometheus", "value": "prometheus"}
                v["regex"] = ""
                v["hide"] = 2
        d["tags"] = sorted(set(d.get("tags", [])) | {"lab", f"grafana.com-{gid}"})
        links = d.setdefault("links", [])
        links.append({"title": f"source: grafana.com {gid} rev {rev}", "type": "link",
                      "url": f"https://grafana.com/grafana/dashboards/{gid}/", "targetBlank": True})
        dst = OUT / folder / fname
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_text(json.dumps(d, indent=2, sort_keys=False) + "\n")
        print(f"  {gid:>6} rev {rev:<3} -> {dst.relative_to(HERE)}  ({d.get('title')})" + (f"  [{'; '.join(log)}]" if log else ""))


if __name__ == "__main__":
    sys.exit(main())
