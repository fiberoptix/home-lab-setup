#!/bin/bash
#
# setup_fluentbit.sh - Ship this host's logs (journald + Docker containers) to OpenSearch on .188
#
# Usage (two steps, never curl | bash):
#   wget http://192.168.1.195/ubuntu/setup_fluentbit.sh
#   sudo bash setup_fluentbit.sh --role <role> [options]        # install / converge
#   sudo bash setup_fluentbit.sh --role <role> [options] --check
#
# Options:
#   --role <prod|qa|ci|lab|k8s|infra|workstation>   label on every record (matches Prometheus `role`)
#   --mode push      (default) write to OpenSearch https://192.168.1.188:9200 as user `fluentbit`.
#                    Needs /etc/fluent-bit-lab/opensearch_password (0600) - put it there first.
#   --mode export    write enriched JSON lines to /var/log/lab-export/lab-export.jsonl and NEVER
#                    open a network connection. For .184 (DMZ: OUT DROP LAN); vm-monitoring-1 pulls
#                    the file over a read-only rrsync key (Andrew, Dec 11 2026, Q11).
#   --tail <name>=<glob>   extra JSON log file, e.g. traefik=/var/log/traefik/access.log
#   --pulled <dir>   (vm-monitoring-1 only) also ship pulled export files <dir>/*/lab-export.jsonl
#
# Phase 22 (Dec 11, 2026). Idempotent: the container carries the hash of its config + definition.
# restart=always (phase22 F1). Fluent Bit's own log lines are dropped to avoid a feedback loop.

set -euo pipefail

IMAGE=fluent/fluent-bit:5.2.1
NAME=fluent-bit
ETC=/etc/fluent-bit-lab
STATE=/var/lib/fluent-bit-lab
EXPORT_DIR=/var/log/lab-export
OS_HOST=192.168.1.188

ROLE=""; MODE=push; CHECK_ONLY=0; TAILS=(); PULLED=""
while [ $# -gt 0 ]; do
    case "$1" in
        --role) ROLE="$2"; shift ;;
        --mode) MODE="$2"; shift ;;
        --tail) TAILS+=("$2"); shift ;;
        --pulled) PULLED="$2"; shift ;;
        --check) CHECK_ONLY=1 ;;
        *) echo "unknown option $1"; exit 1 ;;
    esac; shift
done
[ "$EUID" -eq 0 ] || { echo "ERROR: run with sudo"; exit 1; }
[ -n "$ROLE" ] || { echo "ERROR: --role is required"; exit 1; }
case "$MODE" in push|export) ;; *) echo "ERROR: --mode push|export"; exit 1 ;; esac
command -v docker >/dev/null || { echo "ERROR: no docker on this host"; exit 1; }

ok()   { printf '  ok   %s\n' "$*"; }
need() { printf '  ->   %s\n' "$*"; CHANGES=$((CHANGES+1)); }
die()  { printf '  FAIL %s\n' "$*" >&2; exit 1; }
CHANGES=0
HOST=$(hostname)
echo "== Fluent Bit ${IMAGE##*:} on $HOST (role=$ROLE mode=$MODE) =="

if [ "$MODE" = push ]; then
    [ -s "$ETC/opensearch_password" ] || die "$ETC/opensearch_password missing - copy the fluentbit password there (0600) first"
fi

# ---------------------------------------------------------------- config files
CONF=$(cat <<EOF
# Managed by setup_fluentbit.sh (home-lab-setup, Phase 22). Edit the script, not this file.
[SERVICE]
    Flush                     5
    Log_Level                 warn
    Parsers_File              /lab/parsers.conf
    HTTP_Server               On
    HTTP_Listen               0.0.0.0
    HTTP_Port                 2020
    storage.path              /state/buffer
    storage.sync              normal
    storage.backlog.mem_limit 16M

[INPUT]
    Name              systemd
    Tag               journal
    Path              /var/log/journal
    DB                /state/journal.db
    Read_From_Tail    On
    Strip_Underscores On
    Max_Entries       1000
    storage.type      filesystem

[INPUT]
    Name              tail
    Tag               docker.*
    Path              /var/lib/docker/containers/*/*-json.log
    Parser            docker
    DB                /state/docker.db
    Read_from_Head    Off
    Refresh_Interval  10
    Mem_Buf_Limit     16MB
    Skip_Long_Lines   On
    storage.type      filesystem
EOF
)
for t in "${TAILS[@]}"; do
    n=${t%%=*}; g=${t#*=}
    CONF+=$(printf '\n\n[INPUT]\n    Name              tail\n    Tag               file.%s\n    Path              %s\n    Parser            %s\n    DB                /state/file-%s.db\n    Read_from_Head    Off\n    Mem_Buf_Limit     16MB\n    Skip_Long_Lines   On\n    storage.type      filesystem' \
        "$n" "$g" "$([ "$n" = traefik ] && echo traefik || echo json)" "$n")
done
if [ -n "$PULLED" ]; then
    CONF+=$(printf '\n\n[INPUT]\n    Name              tail\n    Tag               pulled.*\n    Path              /pulled/*/lab-export.jsonl\n    Parser            pulled\n    DB                /state/pulled.db\n    Read_from_Head    On\n    Mem_Buf_Limit     32MB\n    Skip_Long_Lines   On\n    storage.type      filesystem')
fi
CONF+=$(printf '\n\n[FILTER]\n    Name    lua\n    Match   *\n    script  /lab/lab.lua\n    call    enrich')
if [ "$MODE" = push ]; then
    CONF+=$(cat <<EOF


[OUTPUT]
    Name                     opensearch
    Match                    *
    Host                     $OS_HOST
    Port                     9200
    tls                      On
    tls.verify               Off
    HTTP_User                fluentbit
    HTTP_Passwd              \${OS_PASSWORD}
    Logstash_Format          On
    Logstash_Prefix          logs-misc
    Logstash_Prefix_Key      index_prefix
    Logstash_DateFormat      %Y.%m.%d
    Suppress_Type_Name       On
    Replace_Dots             On
    Generate_ID              On
    Trace_Error              On
    Retry_Limit              no_limits
    storage.total_limit_size 512M
EOF
)
else
    CONF+=$(cat <<EOF


[OUTPUT]
    Name    file
    Match   *
    Path    /export
    File    lab-export.jsonl
    Format  plain
EOF
)
fi

PARSERS=$(cat <<'EOF'
[PARSER]
    Name        docker
    Format      json
    Time_Key    time
    Time_Format %Y-%m-%dT%H:%M:%S.%L
    Time_Keep   Off

[PARSER]
    Name        json
    Format      json

[PARSER]
    Name        traefik
    Format      json
    Time_Key    time
    Time_Format %Y-%m-%dT%H:%M:%S%z
    Time_Keep   On

# export files from a DMZ host: already enriched, timestamp in @timestamp
[PARSER]
    Name        pulled
    Format      json
    Time_Key    @timestamp
    Time_Format %Y-%m-%dT%H:%M:%S.%LZ
    Time_Keep   On
EOF
)

LUA=$(cat <<'EOF'
-- Managed by setup_fluentbit.sh (Phase 22). One record shape for every source:
-- host, role, source, unit|container, compose_project, message, level, index_prefix.
local HOST   = os.getenv("LAB_HOST") or "unknown"
local ROLE   = os.getenv("LAB_ROLE") or "unknown"
local EXPORT = os.getenv("LAB_EXPORT") == "1"
local LEVELS = { ["0"]="emerg", ["1"]="alert", ["2"]="crit", ["3"]="err",
                 ["4"]="warning", ["5"]="notice", ["6"]="info", ["7"]="debug" }
local DROP_J = { "CURSOR", "REALTIME_TIMESTAMP", "MONOTONIC_TIMESTAMP", "BOOT_ID", "MACHINE_ID",
                 "SOURCE_REALTIME_TIMESTAMP", "SOURCE_MONOTONIC_TIMESTAMP", "CAP_EFFECTIVE",
                 "SELINUX_CONTEXT", "STREAM_ID", "SYSTEMD_INVOCATION_ID", "RUNTIME_SCOPE" }
local cache = {}

local function docker_meta(id)
  if cache[id] then return cache[id] end
  local m = { name = string.sub(id, 1, 12) }
  local f = io.open("/var/lib/docker/containers/" .. id .. "/config.v2.json", "r")
  if f then
    local s = f:read("*a"); f:close()
    m.name    = s:match('"Name":"/?([^"]+)"') or m.name
    m.project = s:match('"com%.docker%.compose%.project":"([^"]*)"')
             or s:match('"com%.docker%.swarm%.service%.name":"([^"]*)"')
  end
  cache[id] = m
  return m
end

function enrich(tag, ts, r)
  if string.sub(tag, 1, 7) == "pulled." then return 0, ts, r end   -- enriched on the DMZ host
  r.host = HOST; r.role = ROLE
  if tag == "journal" then
    r.source  = "journal"
    r.message = r.MESSAGE; r.MESSAGE = nil
    r.unit    = r.SYSTEMD_UNIT or r.SYSLOG_IDENTIFIER
    if r.PRIORITY then r.level = LEVELS[tostring(r.PRIORITY)] end
    for _, k in ipairs(DROP_J) do r[k] = nil end
  elseif string.sub(tag, 1, 7) == "docker." then
    local id = tag:match("containers%.(%x+)%.")
    if id then local m = docker_meta(id); r.container = m.name; r.compose_project = m.project end
    if r.container == "fluent-bit" then return -1, ts, r end           -- no feedback loop
    r.source  = "docker"
    r.message = r.log and string.gsub(r.log, "\n$", "") or nil; r.log = nil
  elseif string.sub(tag, 1, 5) == "file." then
    r.source = string.sub(tag, 6)
    if r.source == "traefik" then
      r.message = string.format("%s %s %s %s", r.RequestMethod or "-", r.RequestHost or "-",
                                r.RequestPath or "-", tostring(r.DownstreamStatus or "-"))
      r.container = "traefik"
    end
  end
  r.index_prefix = "logs-" .. (r.source or "misc")
  if EXPORT then
    r["@timestamp"] = os.date("!%Y-%m-%dT%H:%M:%S", math.floor(ts)) ..
                      string.format(".%03dZ", math.floor((ts % 1) * 1000))
  end
  return 2, ts, r
end
EOF
)

# ---------------------------------------------------------------- converge files
[ -d "$ETC" ] || { need "create $ETC"; [ "$CHECK_ONLY" -eq 1 ] || install -d -m 0750 "$ETC"; }
[ -d "$STATE" ] || { need "create $STATE"; [ "$CHECK_ONLY" -eq 1 ] || install -d -m 0750 "$STATE"; }
if [ "$MODE" = export ] && [ ! -d "$EXPORT_DIR" ]; then
    need "create $EXPORT_DIR"; [ "$CHECK_ONLY" -eq 1 ] || install -d -m 0755 "$EXPORT_DIR"
fi
put() { # name content
    if [ -f "$ETC/$1" ] && [ "$(cat "$ETC/$1")" = "$2" ]; then ok "$ETC/$1 current"; else
        need "write $ETC/$1"; [ "$CHECK_ONLY" -eq 1 ] || printf '%s\n' "$2" > "$ETC/$1"; fi
}
put fluent-bit.conf "$CONF"
put parsers.conf "$PARSERS"
put lab.lua "$LUA"

if [ "$MODE" = export ]; then
    LR=$(printf '%s\n' "# Managed by setup_fluentbit.sh (Phase 22): the pulled export file, kept small" \
        "$EXPORT_DIR/lab-export.jsonl {" "    daily" "    maxsize 200M" "    rotate 1" "    copytruncate" "    missingok" "    notifempty" "}")
    if [ -f /etc/logrotate.d/lab-export ] && [ "$(cat /etc/logrotate.d/lab-export)" = "$LR" ]; then ok "logrotate lab-export current"
    else need "write /etc/logrotate.d/lab-export"; [ "$CHECK_ONLY" -eq 1 ] || printf '%s\n' "$LR" > /etc/logrotate.d/lab-export; fi
fi

# ---------------------------------------------------------------- container
RUN=( --name "$NAME" --restart always --detach
      --env LAB_HOST="$HOST" --env LAB_ROLE="$ROLE" --env LAB_EXPORT="$([ "$MODE" = export ] && echo 1 || echo 0)"
      --volume /var/log/journal:/var/log/journal:ro --volume /etc/machine-id:/etc/machine-id:ro
      --volume /var/lib/docker/containers:/var/lib/docker/containers:ro
      --volume "$ETC":/lab:ro --volume "$STATE":/state
      --log-opt max-size=10m --log-opt max-file=3 )
for t in "${TAILS[@]}"; do g=${t#*=}; d=$(dirname "$g"); RUN+=( --volume "$d:$d:ro" ); done
[ -n "$PULLED" ] && RUN+=( --volume "$PULLED:/pulled:ro" )
if [ "$MODE" = push ]; then
    RUN+=( --publish 2020:2020 )
else
    RUN+=( --network none --volume "$EXPORT_DIR":/export )
fi
HASH=$( { printf '%s ' "$IMAGE" "${RUN[@]}"; printf '%s' "$CONF$PARSERS$LUA"; } | sha256sum | cut -c1-16)

CUR_HASH=$(docker inspect -f '{{index .Config.Labels "lab.config-hash"}}' "$NAME" 2>/dev/null || true)
CUR_STATE=$(docker inspect -f '{{.State.Status}}' "$NAME" 2>/dev/null || true)
if [ "$CUR_HASH" = "$HASH" ] && [ "$CUR_STATE" = running ]; then
    ok "container $NAME running with current definition ($HASH)"
else
    need "container $NAME: ${CUR_STATE:-absent}${CUR_HASH:+ (hash $CUR_HASH)} -> running ($HASH)"
    if [ "$CHECK_ONLY" -eq 0 ]; then
        docker pull -q "$IMAGE" >/dev/null
        docker rm -f "$NAME" >/dev/null 2>&1 || true
        if [ "$MODE" = push ]; then
            OS_PASSWORD=$(cat "$ETC/opensearch_password") docker run "${RUN[@]}" --env OS_PASSWORD \
                --label "lab.config-hash=$HASH" --label "lab.managed-by=setup_fluentbit.sh" \
                "$IMAGE" /fluent-bit/bin/fluent-bit -c /lab/fluent-bit.conf >/dev/null
        else
            docker run "${RUN[@]}" --label "lab.config-hash=$HASH" --label "lab.managed-by=setup_fluentbit.sh" \
                "$IMAGE" /fluent-bit/bin/fluent-bit -c /lab/fluent-bit.conf >/dev/null
        fi
    fi
fi

# ---------------------------------------------------------------- verify
if [ "$CHECK_ONLY" -eq 0 ]; then
    sleep 8
    [ "$(docker inspect -f '{{.State.Status}}' "$NAME")" = running ] || { docker logs --tail 20 "$NAME"; die "container not running"; }
    ERRS=$(docker logs --since 1m "$NAME" 2>&1 | grep -cE '\[error\]|\[ warn\].*(fail|denied|401|403)' || true)
    [ "$ERRS" -eq 0 ] && ok "running, no errors in its log" || { docker logs --since 1m "$NAME" 2>&1 | tail -5; printf '  warn %s error lines\n' "$ERRS"; }
    if [ "$MODE" = push ]; then
        P=$(curl -fs http://127.0.0.1:2020/api/v2/metrics/prometheus | awk '/^fluentbit_output_proc_records_total/{s+=$2} END{print s+0}')
        ok "records delivered to OpenSearch so far: $P"
    else
        ok "export file: $(stat -c %s "$EXPORT_DIR/lab-export.jsonl" 2>/dev/null || echo 0) bytes"
    fi
fi
echo "== $CHANGES change(s)$([ "$CHECK_ONLY" -eq 1 ] && echo ' needed (--check: nothing done)') =="
