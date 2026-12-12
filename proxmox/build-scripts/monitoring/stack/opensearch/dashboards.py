#!/usr/bin/env python3
"""dashboards.py — OpenSearch Dashboards saved objects for the lab logs (Phase 22).

Runs ON vm-monitoring-1:   sudo python3 /opt/monitoring/opensearch/dashboards.py
Idempotent: every object has a fixed id and is written with overwrite=true. Edit HERE, not in the UI
(UI edits are overwritten by the next run).

Design: every dashboard = a DQL query (its scope) + the same frame — nav bar, dropdown controls (host, environment,
source, container, unit, level), counts, volume-by-level — + its own panels + saved searches (log tables).
Clicking any chart slice / bar / table row adds a filter to the whole dashboard; the search bar takes DQL
(e.g.  level:err   message:timeout   container:capricorn* and level:(err or warning)).
`level` is normalised for every source (journald PRIORITY, container text, app JSON, Traefik status) by the
Fluent Bit lab.lua: crit, err, warning, notice, info, debug.
"""
import base64, json, ssl, sys, urllib.request

OSD = "http://localhost:5601"
IDX = "logs-all"                    # index pattern id (title logs-*)
PW = open("/opt/monitoring/secrets/opensearch_admin_password").read().strip()
AUTH = "Basic " + base64.b64encode(f"admin:{PW}".encode()).decode()
VER = "3.10.0"


def ss(query="", with_index=True):
    d = {"query": {"query": query, "language": "kuery"}, "filter": []}
    if with_index:
        d["indexRefName"] = "kibanaSavedObjectMeta.searchSourceJSON.index"
    return json.dumps(d)


IDXREF = [{"name": "kibanaSavedObjectMeta.searchSourceJSON.index", "type": "index-pattern", "id": IDX}]
OBJS = []


def vis(oid, title, vtype, params, aggs, query="", desc=""):
    OBJS.append({"type": "visualization", "id": oid, "attributes": {
        "title": title, "description": desc, "version": 1, "uiStateJSON": "{}",
        "visState": json.dumps({"title": title, "type": vtype, "params": params, "aggs": aggs}),
        "kibanaSavedObjectMeta": {"searchSourceJSON": ss(query)}}, "references": IDXREF})
    return oid


def search(oid, title, query, columns, desc=""):
    OBJS.append({"type": "search", "id": oid, "attributes": {
        "title": title, "description": desc, "columns": columns, "sort": [["@timestamp", "desc"]],
        "kibanaSavedObjectMeta": {"searchSourceJSON": json.dumps({
            "query": {"query": query, "language": "kuery"}, "filter": [], "highlightAll": True, "version": True,
            "indexRefName": "kibanaSavedObjectMeta.searchSourceJSON.index"})}}, "references": IDXREF})
    return oid


COUNT = {"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {}}


def terms(field, schema, size=10, missing=None, aid="2"):
    p = {"field": field, "size": size, "order": "desc", "orderBy": "1", "otherBucket": True, "otherBucketLabel": "Other"}
    if missing:
        p.update({"missingBucket": True, "missingBucketLabel": missing})
    return {"id": aid, "enabled": True, "type": "terms", "schema": schema, "params": p}


DATE = {"id": "2", "enabled": True, "type": "date_histogram", "schema": "segment",
        "params": {"field": "@timestamp", "interval": "auto", "min_doc_count": 1, "extended_bounds": {},
                   "useNormalizedOpenSearchInterval": True, "drop_partials": False}}


def bars(oid, title, split, query="", missing=None):
    params = {"type": "histogram", "addTooltip": True, "addLegend": True, "legendPosition": "right", "times": [],
              "grid": {"categoryLines": False},
              "categoryAxes": [{"id": "CategoryAxis-1", "type": "category", "position": "bottom", "show": True,
                                "scale": {"type": "linear"}, "labels": {"show": True, "filter": True, "truncate": 100}, "title": {}}],
              "valueAxes": [{"id": "ValueAxis-1", "name": "LeftAxis-1", "type": "value", "position": "left", "show": True,
                             "scale": {"type": "linear", "mode": "normal"}, "labels": {"show": True, "rotate": 0, "filter": False, "truncate": 100},
                             "title": {"text": "log lines"}}],
              "seriesParams": [{"show": True, "type": "histogram", "mode": "stacked", "data": {"label": "Count", "id": "1"},
                                "valueAxis": "ValueAxis-1", "drawLinesBetweenPoints": True, "showCircles": True}],
              "labels": {"show": False}, "thresholdLine": {"show": False, "value": 10, "width": 1, "style": "full", "color": "#E7664C"}}
    return vis(oid, title, "histogram", params, [COUNT, DATE, terms(split, "group", 12, missing, "3")], query)


def pie(oid, title, field, query="", missing=None, size=15):
    return vis(oid, title, "pie", {"type": "pie", "addTooltip": True, "addLegend": True, "legendPosition": "right", "isDonut": True,
                                   "labels": {"show": False, "values": True, "last_level": True, "truncate": 100}},
               [COUNT, terms(field, "segment", size, missing)], query)


def table(oid, title, fields, query="", size=15, metric=None):
    aggs = [metric or COUNT] + [terms(f, "bucket", size, "(none)", str(i + 2)) for i, f in enumerate(fields)]
    return vis(oid, title, "table", {"perPage": 10, "showPartialRows": False, "showMetricsAtAllLevels": False, "showTotal": False,
                                     "totalFunc": "sum", "percentageCol": ""}, aggs, query)


def metric(oid, title, query="", label=""):
    return vis(oid, title, "metric", {"type": "metric", "addTooltip": True, "addLegend": False, "metric": {
        "percentageMode": False, "useRanges": False, "colorSchema": "Green to Red", "metricColorMode": "None",
        "colorsRange": [{"from": 0, "to": 10000}], "labels": {"show": True}, "invertColors": False,
        "style": {"bgFill": "#000", "bgColor": False, "labelColor": False, "subText": label, "fontSize": 36}}},
        [{"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {"customLabel": label}}], query)


def markdown(oid, title, md):
    OBJS.append({"type": "visualization", "id": oid, "attributes": {
        "title": title, "description": "", "version": 1, "uiStateJSON": "{}",
        "visState": json.dumps({"title": title, "type": "markdown", "aggs": [],
                                "params": {"markdown": md, "fontSize": 11, "openLinksInNewTab": False}}),
        "kibanaSavedObjectMeta": {"searchSourceJSON": ss("", with_index=False)}}, "references": []})
    return oid


def controls(oid):
    fields = [("host", "Host"), ("role", "Environment"), ("source", "Source"), ("container", "Container"),
              ("unit", "systemd unit"), ("level", "Level")]
    ctl, refs = [], []
    for i, (f, label) in enumerate(fields):
        ctl.append({"id": str(i + 1), "fieldName": f, "label": label, "type": "list", "parent": "",
                    "options": {"type": "terms", "multiselect": True, "dynamicOptions": True, "size": 50, "order": "desc"},
                    "indexPatternRefName": f"control_{i}_index_pattern"})
        refs.append({"name": f"control_{i}_index_pattern", "type": "index-pattern", "id": IDX})
    OBJS.append({"type": "visualization", "id": oid, "attributes": {
        "title": "Filters", "description": "", "version": 1, "uiStateJSON": "{}",
        "visState": json.dumps({"title": "Filters", "type": "input_control_vis", "aggs": [],
                                "params": {"controls": ctl, "updateFiltersOnChange": True, "useTimeFilter": True, "pinFilters": False}}),
        "kibanaSavedObjectMeta": {"searchSourceJSON": ss("", with_index=False)}}, "references": refs})
    return oid


# ── shared building blocks ──────────────────────────────────────────────────────────────
COLS = ["host", "source", "container", "unit", "level", "message"]
V_CTL = controls("lab-v-controls")
V_TOTAL = metric("lab-v-total", "Log lines", label="log lines")
V_ERR = metric("lab-v-errors", "Errors (err / crit)", "level:(err or crit)", "errors")
V_WARN = metric("lab-v-warnings", "Warnings", "level:warning", "warnings")
V_VOL_LEVEL = bars("lab-v-vol-level", "Log volume by level", "level", missing="(no level)")
V_VOL_HOST = bars("lab-v-vol-host", "Log volume by host", "host")
V_PIE_LEVEL = pie("lab-v-pie-level", "Share by level (click to filter)", "level", missing="(no level)")
V_PIE_HOST = pie("lab-v-pie-host", "Share by host (click to filter)", "host")
V_PIE_ENV = pie("lab-v-pie-env", "Share by environment (role)", "role")
V_TBL_CTR = table("lab-v-tbl-containers", "Top containers", ["container"])
V_TBL_UNIT = table("lab-v-tbl-units", "Top systemd units", ["unit"], "source:journal")
V_TBL_SRC = table("lab-v-tbl-sources", "Top sources", ["source"])
V_TBL_ERRBY = table("lab-v-tbl-errby", "Errors + warnings by host / container / unit", ["host", "container", "unit"],
                    "level:(err or crit or warning)", size=10)
S_ALL = search("lab-s-all", "All log lines (newest first)", "", COLS)
S_ERR = search("lab-s-errors", "Errors and warnings", "level:(err or crit or warning)", COLS)

DASHES = [  # id, title, scope DQL, description, extra panels [(id, kind, w, h)], extra searches
    ("lab-logs-overview", "Lab Logs — Overview", "", "Every shipping host. Start here, click down.",
     [(V_VOL_HOST, "v", 24, 11), (V_TBL_CTR, "v", 12, 11), (V_TBL_UNIT, "v", 12, 11), (V_TBL_ERRBY, "v", 48, 11)], []),
    ("lab-logs-hosts", "Hosts & VMs (system / journald)", "source:journal",
     "Systemd journal of every host: failed units, SSH, kernel and OOM.",
     [(V_PIE_HOST, "v", 16, 11), (V_TBL_UNIT, "v", 16, 11), (V_TBL_ERRBY, "v", 16, 11)],
     [search("lab-s-failed-units", "Failed / crashed units", 'message:"Failed with result" or message:"entered failed state" or message:"Main process exited"', COLS),
      search("lab-s-ssh", "SSH logins and failures", 'unit:ssh.service and (message:Accepted or message:Failed or message:Invalid)', COLS),
      search("lab-s-oom-kernel", "Kernel / OOM", 'unit:kernel or message:"Out of memory" or message:oom-kill or message:oom_reaper', COLS)]),
    ("lab-logs-pve", "PVE host (Z6, .150)", "host:pve",
     "Proxmox VE host: pvedaemon tasks, pveproxy logins, vzdump, ZFS (zed), SMART, firewall.",
     [(V_TBL_UNIT, "v", 24, 11), (V_VOL_HOST, "v", 24, 11)],
     [search("lab-s-pve-tasks", "PVE tasks (pvedaemon / pvescheduler / qmeventd)", "unit:pvedaemon.service or unit:pvescheduler.service or unit:qmeventd.service", COLS),
      search("lab-s-pve-auth", "Web UI / API logins (pveproxy, pvedaemon auth)", 'message:"authentication failure" or message:"successful auth"', COLS),
      search("lab-s-pve-storage", "Storage: ZFS (zed), SMART, vzdump", "unit:zfs-zed.service or unit:smartd.service or message:vzdump", COLS)]),
    ("lab-logs-swarm", "Docker Swarm (.191-.193)", "host:docker-swarm-*",
     "Swarm managers/workers: task containers (Capricorn Swarm stack) and the docker daemon (raft, scheduling).",
     [(V_PIE_HOST, "v", 12, 11), (V_TBL_CTR, "v", 18, 11), (table("lab-v-tbl-services", "Swarm services / compose projects", ["compose_project"]), "v", 18, 11)],
     [search("lab-s-swarm-daemon", "docker daemon (swarm raft / scheduling)", "unit:docker.service or unit:containerd.service", COLS)]),
    ("lab-logs-capricorn", "App — Capricorn (QA, PROD, Swarm, dev)", "container:capricorn*",
     "Capricorn containers everywhere; Environment = role (qa .180, prod .184, lab Swarm, workstation dev).",
     [(V_PIE_ENV, "v", 12, 11), (V_TBL_CTR, "v", 12, 11), (V_VOL_HOST, "v", 24, 11)], []),
    ("lab-logs-dionysus", "App — Dionysus (QA, PROD, dev)", "container:dionysus*",
     "Dionysus containers; Environment = role.",
     [(V_PIE_ENV, "v", 12, 11), (V_TBL_CTR, "v", 12, 11), (V_VOL_HOST, "v", 24, 11)], []),
    ("lab-logs-edge", "PROD edge — Traefik on .184", "host:vm-www-1 and (source:traefik or container:traefik)",
     "Every public request (access log, pulled from the DMZ) + Traefik's own log. level: 5xx=err, 4xx=warning.",
     [(bars("lab-v-tr-status", "Requests by HTTP status", "DownstreamStatus", "source:traefik"), "v", 24, 11),
      (pie("lab-v-tr-routers", "By router (site)", "RouterName", "source:traefik"), "v", 24, 11),
      (table("lab-v-tr-clients", "Top client IPs", ["ClientHost"], "source:traefik"), "v", 16, 11),
      (table("lab-v-tr-paths", "Top paths", ["RequestHost", "RequestPath"], "source:traefik"), "v", 16, 11),
      (table("lab-v-tr-slowpaths", "Slowest paths (avg Duration, nanoseconds)", ["RequestPath"], "source:traefik", 10,
             {"id": "1", "enabled": True, "type": "avg", "schema": "metric", "params": {"field": "Duration", "customLabel": "avg Duration (ns)"}}), "v", 16, 11)],
     [search("lab-s-tr-errors", "4xx / 5xx requests", "source:traefik and DownstreamStatus >= 400",
             ["ClientHost", "RequestHost", "RequestMethod", "RequestPath", "DownstreamStatus", "RouterName", "request_User-Agent"]),
      search("lab-s-tr-slow", "Slow requests (> 1 s)", "source:traefik and Duration > 1000000000",
             ["ClientHost", "RequestHost", "RequestPath", "DownstreamStatus", "Duration", "RouterName"]),
      search("lab-s-tr-all", "All public requests", "source:traefik",
             ["ClientHost", "RequestHost", "RequestMethod", "RequestPath", "DownstreamStatus", "Duration", "RouterName", "request_User-Agent"])]),
    ("lab-logs-matomo", "App — Matomo (.184)", "container:matomo* or RouterName:matomo-ui@docker",
     "Matomo app + MariaDB containers and requests to the LAN-only UI (:8443).",
     [(V_TBL_CTR, "v", 24, 11), (bars("lab-v-mt-status", "UI requests by status", "DownstreamStatus", "source:traefik"), "v", 24, 11)], []),
    ("lab-logs-gitlab", "GitLab + runner (.181, .182)", "host:vm-gitlab-1 or host:vm-gitrun-1",
     "GitLab app logs (Rails 4xx/5xx + slow, exceptions, Sidekiq/Gitaly/Workhorse warnings+, registry, nginx errors) + journals.",
     [(V_TBL_SRC, "v", 16, 11), (V_TBL_UNIT, "v", 16, 11), (V_PIE_HOST, "v", 16, 11)],
     [search("lab-s-gitlab-app", "GitLab application logs (warnings and up)", "source:gitlab-*", COLS + ["status", "path", "correlation_id"]),
      search("lab-s-gitlab-runner", "gitlab-runner (jobs on .182)", "unit:gitlab-runner.service", COLS)]),
    ("lab-logs-sonarqube", "App — SonarQube (.183)", "host:vm-sonarqube-1",
     "SonarQube container (web, compute engine, Elasticsearch) + host journal.",
     [(V_TBL_CTR, "v", 24, 11), (V_TBL_UNIT, "v", 24, 11)], []),
    ("lab-logs-jenkins", "App — Jenkins (.185, Phase 17 on hold)", "host:vm-jenkins-1",
     "Jenkins runs as the systemd unit jenkins.service.",
     [(V_TBL_UNIT, "v", 24, 11), (V_VOL_HOST, "v", 24, 11)],
     [search("lab-s-jenkins", "jenkins.service", "unit:jenkins.service", COLS)]),
    ("lab-logs-monitoring", "Monitoring stack (.188)", "host:vm-monitoring-1",
     "Prometheus, Alertmanager, Grafana, OpenSearch, Dashboards, exporters, portal, Fluent Bit (incl. the .184 pull).",
     [(V_TBL_CTR, "v", 24, 11), (V_TBL_UNIT, "v", 24, 11)], []),
    # Phase 23: kc_* fields are extracted from Keycloak's [org.keycloak.events] lines by setup_fluentbit.sh (lab.lua)
    ("lab-logs-sso-dns", "SSO (Keycloak, .189) & edge (DNS + proxy, .190)", "host:vm-sso-1 or host:vm-edge-1",
     "Who logged in to which app, failed logins (user / IP / reason), Keycloak + Traefik + Postgres on vm-sso-1, CoreDNS + edge Traefik on vm-edge-1.",
     [(metric("lab-v-kc-logins", "Successful logins", "kc_event:LOGIN", "logins"), "v", 12, 7),
      (metric("lab-v-kc-failed", "Failed logins", "kc_event:LOGIN_ERROR", "failed logins"), "v", 12, 7),
      (bars("lab-v-kc-events", "Login events over time", "kc_event", "_exists_:kc_event"), "v", 24, 11),
      (table("lab-v-kc-byuser", "Logins by user / app", ["kc_user", "kc_client"], "kc_event:LOGIN"), "v", 16, 11),
      (table("lab-v-kc-failby", "Failed logins: user / IP / reason", ["kc_user", "kc_ip", "kc_error"], "kc_event:LOGIN_ERROR"), "v", 16, 11),
      (pie("lab-v-kc-apps", "Logins by app (client)", "kc_client", "kc_event:LOGIN"), "v", 16, 11),
      (V_TBL_CTR, "v", 48, 9)],
     [search("lab-s-kc-events", "Login events (newest first)", "_exists_:kc_event",
             ["kc_event", "kc_user", "kc_client", "kc_ip", "kc_error", "kc_realm"]),
      search("lab-s-kc-warn", "Keycloak warnings and errors", "container:keycloak and level:(warning or err or crit)", COLS),
      search("lab-s-coredns", "CoreDNS (lab DNS on vm-edge-1)", "container:coredns", COLS),
      search("lab-s-edge", "Edge proxy (Traefik on vm-edge-1)", "host:vm-edge-1 and container:traefik", COLS)]),
    ("lab-logs-portainer", "Portainer (server .180 + agents)", "container:portainer*",
     "Portainer server on vm-docker-qa-1 and its agents on .183 .188 .189 .190 and the Swarm (task names portainer-agent_agent.*).",
     [(V_PIE_HOST, "v", 16, 11), (V_TBL_CTR, "v", 16, 11), (V_TBL_ERRBY, "v", 16, 11)],
     [search("lab-s-portainer-warn", "Portainer warnings and errors", "container:portainer* and level:(warning or err or crit)", COLS)]),
]

NAV = ("**Lab logs:** " + " · ".join(f"[{t.split(' (')[0]}](#/view/{i})" for i, t, *_ in DASHES)
       + "  \n_Click any chart slice, bar or table row to filter the whole page · dropdowns below · search bar = DQL, e.g._ "
         "`level:err` · `message:timeout` · `container:capricorn* and level:(err or warning)` · `host:vm-www-1 and not unit:cron.service`")
V_NAV = markdown("lab-v-nav", "Navigation", NAV)

for did, title, scope, desc, extra, searches in DASHES:
    panels, refs = [], []

    def add(oid, kind, x, y, w, h):
        n = len(panels)
        panels.append({"embeddableConfig": {}, "gridData": {"x": x, "y": y, "w": w, "h": h, "i": str(n + 1)},
                       "panelIndex": str(n + 1), "version": VER, "panelRefName": f"panel_{n}"})
        refs.append({"name": f"panel_{n}", "type": "search" if kind == "s" else "visualization", "id": oid})

    add(V_NAV, "v", 0, 0, 48, 5)
    add(V_CTL, "v", 0, 5, 30, 7)
    add(V_TOTAL, "v", 30, 5, 6, 7); add(V_ERR, "v", 36, 5, 6, 7); add(V_WARN, "v", 42, 5, 6, 7)
    add(V_VOL_LEVEL, "v", 0, 12, 32, 11); add(V_PIE_LEVEL, "v", 32, 12, 16, 11)
    x, y, rowh = 0, 23, 0
    for oid, kind, w, h in extra:
        if x + w > 48:
            x, y = 0, y + rowh; rowh = 0
        add(oid, kind, x, y, w, h); x += w; rowh = max(rowh, h)
    y += rowh
    for s in searches + [S_ERR, S_ALL]:
        add(s, "s", 0, y, 48, 15); y += 15
    OBJS.append({"type": "dashboard", "id": did, "attributes": {
        "title": title, "description": desc, "hits": 0, "version": 1, "timeRestore": True,
        "timeFrom": "now-24h", "timeTo": "now", "refreshInterval": {"pause": False, "value": 60000},
        "optionsJSON": json.dumps({"hidePanelTitles": False, "useMargins": True}),
        "panelsJSON": json.dumps(panels),
        "kibanaSavedObjectMeta": {"searchSourceJSON": json.dumps({"query": {"query": scope, "language": "kuery"}, "filter": []})}},
        "references": refs})

# index pattern recreated WITHOUT a cached field list, so new fields (level on containers, logs-app-*) appear
OBJS.insert(0, {"type": "index-pattern", "id": IDX, "attributes": {"title": "logs-*", "timeFieldName": "@timestamp"}})


def call(method, path, body=None):
    req = urllib.request.Request(OSD + path, method=method, data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": AUTH, "osd-xsrf": "true", "securitytenant": "global",
                                          "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)


res = call("POST", "/api/saved_objects/_bulk_create?overwrite=true", OBJS)
errs = [o for o in res["saved_objects"] if "error" in o]
for o in errs:
    print("  ERROR", o["type"], o["id"], o["error"])
kinds = {}
for o in res["saved_objects"]:
    kinds[o["type"]] = kinds.get(o["type"], 0) + 1
print(f"  saved objects written: {kinds}  errors: {len(errs)}")
call("POST", "/api/opensearch-dashboards/settings", {"changes": {"defaultIndex": IDX, "defaultRoute": "/app/dashboards#/view/lab-logs-overview"}})
print("  default index = logs-*; home route = Lab Logs — Overview")
sys.exit(1 if errs else 0)
