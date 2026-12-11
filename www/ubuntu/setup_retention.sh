#!/bin/bash
#
# setup_retention.sh - Retention + pruning for a Docker host (Phase 22 follow-up, Dec 11 2026)
#
# Usage (two steps, never curl | bash):
#   wget http://192.168.1.195/ubuntu/setup_retention.sh
#   sudo bash setup_retention.sh --profile <standard|prod|runner|workstation> [--check]
#
# Andrew's rule (Dec 11, 2026): 90 days of logs, 30 days of images.
#
# INSTALLS (idempotent; a second run reports "0 changes"):
#   1. journald drop-in  : MaxRetentionSec=90day, SystemMaxUse=1G          (journald restarted - harmless)
#   2. docker daemon.json: log-driver json-file, max-size 50m x 5 files    (MERGED into the existing file,
#      validated with `dockerd --validate`; NOT applied until dockerd next restarts - i.e. the next refresh.sh
#      reboot - and only for containers created after that. Restarting dockerd here would restart every
#      container: that is how Traefik stayed down 67 h on Dec 8, phase22 F1)
#   3. /usr/local/sbin/lab-prune.sh + lab-prune.timer (weekly, Sun ~04:30, Persistent)
#      writes lab_prune_* metrics for node_exporter's textfile collector (alert: LabPruneStale)
#   4. snapd refresh.retain=2
#
# PROFILES (what lab-prune.sh removes weekly):
#   all          stopped containers > 30 d, unused images CREATED > 30 d ago, build cache > 30 d,
#                apt-get clean, disabled snap revisions, journald vacuum 90 d
#   standard     + every dangling (untagged) image
#   prod (.184)  dangling images only once > 30 d old - the previous Capricorn/Dionysus image stays for rollback
#   runner (.182)+ every dangling image + GitLab Runner cache volumes (clear-docker-cache prune-volumes)
#   workstation  same as standard (dev box .195)
#
# ⛔ Refuses on .186 (frozen) and the CKA nodes (c03 reset point): they get nothing.
#    k3s/kubeadm hosts clean images themselves (kubelet image GC).

set -euo pipefail

PROFILE=""; CHECK_ONLY=0
while [ $# -gt 0 ]; do
    case "$1" in
        --profile) PROFILE="$2"; shift ;;
        --check) CHECK_ONLY=1 ;;
        *) echo "unknown option $1"; exit 1 ;;
    esac; shift
done
[ "$EUID" -eq 0 ] || { echo "ERROR: run with sudo"; exit 1; }
case "$PROFILE" in standard|prod|runner|workstation) ;; *) echo "ERROR: --profile standard|prod|runner|workstation"; exit 1 ;; esac
case "$(hostname)" in vm-k8-redpanda-1|vm-k8s-cka-*) echo "REFUSED: $(hostname) is frozen / c03-managed - no retention changes here"; exit 1 ;; esac
command -v docker >/dev/null || { echo "ERROR: no docker on this host"; exit 1; }

ok()   { printf '  ok   %s\n' "$*"; }
need() { printf '  ->   %s\n' "$*"; CHANGES=$((CHANGES+1)); }
die()  { printf '  FAIL %s\n' "$*" >&2; exit 1; }
CHANGES=0
echo "== retention on $(hostname) (profile=$PROFILE) =="

put() { # path mode content
    if [ -f "$1" ] && [ "$(cat "$1")" = "$3" ]; then ok "$1 current"; return 1; fi
    need "write $1"; [ "$CHECK_ONLY" -eq 1 ] && return 1
    install -d "$(dirname "$1")"; printf '%s\n' "$3" > "$1"; chmod "$2" "$1"; return 0
}

# 1. journald
if put /etc/systemd/journald.conf.d/90-lab-retention.conf 0644 "$(printf '%s\n' \
    '# Managed by setup_retention.sh (Phase 22). Andrew Dec 11 2026: 90 days of logs.' \
    '# Central copy: OpenSearch on vm-monitoring-1 (ISM logs-90d).' '[Journal]' 'MaxRetentionSec=90day' 'SystemMaxUse=1G')"; then
    systemctl restart systemd-journald
fi

# 2. docker daemon.json log-opts (merge, validate, do NOT restart dockerd)
DJ=/etc/docker/daemon.json
WANT=$(python3 - "$DJ" <<'PY'
import json, sys, os
p = sys.argv[1]
d = json.load(open(p)) if os.path.exists(p) and os.path.getsize(p) else {}
d["log-driver"] = "json-file"
d["log-opts"] = {"max-size": "50m", "max-file": "5"}
print(json.dumps(d, indent=2, sort_keys=True))
PY
)
CUR=$( [ -f "$DJ" ] && python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])), indent=2, sort_keys=True))' "$DJ" 2>/dev/null || echo "")
if [ "$CUR" = "$WANT" ]; then ok "$DJ has log-opts (json-file 50m x 5)"
else
    need "merge log-opts into $DJ (takes effect at the next dockerd restart = next refresh.sh reboot)"
    if [ "$CHECK_ONLY" -eq 0 ]; then
        T=$(mktemp); printf '%s\n' "$WANT" > "$T"
        dockerd --validate --config-file "$T" >/dev/null 2>&1 || { rm -f "$T"; die "dockerd --validate rejected the merged daemon.json - nothing written"; }
        [ -f "$DJ" ] && cp -a "$DJ" "$DJ.bak-$(date +%Y%m%d)"
        install -m 0644 "$T" "$DJ"; rm -f "$T"
    fi
fi

# 3. weekly prune job
case "$PROFILE" in
  prod)   DANGLING='docker image prune -f --filter until=720h' ;;
  *)      DANGLING='docker image prune -f' ;;
esac
EXTRA=""
if [ "$PROFILE" = runner ]; then
  EXTRA='[ -x /usr/share/gitlab-runner/clear-docker-cache ] && /usr/share/gitlab-runner/clear-docker-cache prune-volumes >/dev/null 2>&1 || true'
fi
PRUNE=$(cat <<EOF
#!/bin/bash
# Managed by setup_retention.sh (Phase 22) - profile $PROFILE. Edit the script, not this file.
# Rule (Andrew, Dec 11 2026): 90 days of logs, 30 days of images.
set -uo pipefail
before=\$(df -B1 --output=avail / | tail -1)
docker container prune -f --filter until=720h >/dev/null
$DANGLING >/dev/null
docker image prune -af --filter until=720h >/dev/null
docker builder prune -af --filter until=720h >/dev/null 2>&1 || true
$EXTRA
apt-get clean
snap list --all 2>/dev/null | awk '/disabled/{print \$1, \$3}' | while read -r n r; do snap remove "\$n" --revision="\$r" >/dev/null 2>&1; done
journalctl --vacuum-time=90d >/dev/null 2>&1
after=\$(df -B1 --output=avail / | tail -1)
d=/var/lib/node_exporter/textfile
[ -d "\$d" ] || d=/var/opt/gitlab/node-exporter/textfile_collector   # GitLab's bundled node_exporter (.181)
if [ -d "\$d" ]; then
  printf '# TYPE lab_prune_last_success_timestamp_seconds gauge\nlab_prune_last_success_timestamp_seconds %s\n# TYPE lab_prune_reclaimed_bytes gauge\nlab_prune_reclaimed_bytes %s\n' \
    "\$(date +%s)" "\$(( after > before ? after - before : 0 ))" > "\$d/lab_prune.prom.tmp" && mv "\$d/lab_prune.prom.tmp" "\$d/lab_prune.prom"
fi
logger -t lab-prune "reclaimed \$(( (after - before) / 1048576 )) MB (profile $PROFILE)"
EOF
)
put /usr/local/sbin/lab-prune.sh 0755 "$PRUNE" || true
UNIT=$(printf '%s\n' '[Unit]' 'Description=Weekly lab retention prune (Phase 22: images 30 d, logs 90 d)' '' '[Service]' 'Type=oneshot' 'Nice=10' 'IOSchedulingClass=idle' 'ExecStart=/usr/local/sbin/lab-prune.sh')
TIMER=$(printf '%s\n' '[Unit]' 'Description=Weekly lab retention prune (Phase 22)' '' '[Timer]' 'OnCalendar=Sun *-*-* 04:30' 'RandomizedDelaySec=30min' 'Persistent=true' '' '[Install]' 'WantedBy=timers.target')
R=0
put /etc/systemd/system/lab-prune.service 0644 "$UNIT" && R=1 || true
put /etc/systemd/system/lab-prune.timer 0644 "$TIMER" && R=1 || true
if [ "$CHECK_ONLY" -eq 0 ]; then
    [ "$R" = 1 ] && systemctl daemon-reload
    systemctl is-enabled --quiet lab-prune.timer 2>/dev/null || { need "enable lab-prune.timer"; systemctl enable --now --quiet lab-prune.timer; }
else
    systemctl is-enabled --quiet lab-prune.timer 2>/dev/null && ok "timer enabled" || need "enable lab-prune.timer"
fi

# 4. snap retention
if command -v snap >/dev/null && snap list >/dev/null 2>&1; then
    if [ "$(snap get system refresh.retain 2>/dev/null || true)" = 2 ]; then ok "snap refresh.retain=2"
    else need "snap refresh.retain=2"; [ "$CHECK_ONLY" -eq 1 ] || snap set system refresh.retain=2; fi
fi

echo "== $CHANGES change(s)$([ "$CHECK_ONLY" -eq 1 ] && echo ' needed (--check: nothing done)') =="
[ "$CHECK_ONLY" -eq 0 ] && echo "   next prune: $(systemctl list-timers lab-prune.timer --no-legend | awk '{print $1, $2, $3}')"
true
