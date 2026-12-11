#!/usr/bin/env bash
#
# gitlab-retention.sh — GitLab (.181) retention, run from .195. Phase 22 follow-up (Andrew, Dec 11 2026:
# "30 days of images"; registry cleanup policy approved for the app projects' registries).
#
#   1. Container registry cleanup policy on EVERY project that has container repositories:
#      tags older than 30 d deleted, ALWAYS keep `latest` + the 10 newest per image (runs daily).
#   2. Monthly registry garbage collection (first Sunday 05:00): cleanup policies only delete TAGS;
#      blobs stay on disk until `gitlab-ctl registry-garbage-collect`, which STOPS the registry while it runs.
#   3. gitlab.rb: backup_keep_time 30 d; bundled Prometheus + Alertmanager OFF (Prometheus on .188 scrapes
#      the bundled exporters since Phase 22 Q6) -> reconfigure (~2 min, workhorse blip).
#   4. Remove the bundled Prometheus/Alertmanager data dirs once they are disabled (~4.5 GB).
#
# Idempotent; --check reports only. gitlab.rb is backed up first. Rollback: restore the .bak + reconfigure.
set -euo pipefail
GL=agamache@192.168.1.181
RUNNER=agamache@192.168.1.182
CHECK_ONLY=0; [ "${1:-}" = "--check" ] && CHECK_ONLY=1
gl() { ssh -o BatchMode=yes "$GL" "$@"; }
say() { printf '\n\033[1m━━━ %s\033[0m\n' "$*"; }

say "0. runner idle?"
JOBS=$(ssh -o BatchMode=yes "$RUNNER" 'sudo -n docker ps --format "{{.Names}}" | grep -c "^runner-" || true')
echo "  running CI job containers: $JOBS"
[ "$JOBS" -eq 0 ] || { echo "  a CI job is running — try again later"; exit 1; }

say "1. registry cleanup policies"
gl "sudo -n gitlab-rails runner '
  check = ARGV[0] == \"check\"
  Project.joins(:container_repositories).distinct.each do |p|
    pol = p.container_expiration_policy || p.build_container_expiration_policy
    want = { enabled: true, cadence: \"1d\", older_than: \"30d\", keep_n: 10, name_regex: \".*\", name_regex_keep: \"^latest\$\" }
    same = want.all? { |k, v| pol.public_send(k) == v }
    puts format(\"  %-4s %-40s %s\", same ? \"ok\" : (check ? \"->\" : \"did\"), p.full_path, want.slice(:older_than, :keep_n, :name_regex_keep).to_s)
    pol.update!(want) unless same || check
  end' $([ $CHECK_ONLY -eq 1 ] && echo check || echo apply)"

say "2. monthly registry garbage collection timer"
gl "sudo -n bash -s $CHECK_ONLY" <<'EOF'
CHECK=$1
SVC='[Unit]
Description=GitLab registry garbage collection (Phase 22: tags deleted by cleanup policies -> blobs freed)

[Service]
Type=oneshot
ExecStart=/opt/gitlab/bin/gitlab-ctl registry-garbage-collect -m'
TMR='[Unit]
Description=Monthly GitLab registry GC, first Sunday 05:00 (Phase 22)

[Timer]
OnCalendar=Sun *-*-01..07 05:00
Persistent=true

[Install]
WantedBy=timers.target'
for f in service timer; do
  P=/etc/systemd/system/gitlab-registry-gc.$f; W=$([ $f = service ] && echo "$SVC" || echo "$TMR")
  if [ -f $P ] && [ "$(cat $P)" = "$W" ]; then echo "  ok   $P"; else echo "  ->   write $P"; [ "$CHECK" = 1 ] || printf '%s\n' "$W" > $P; fi
done
[ "$CHECK" = 1 ] || { systemctl daemon-reload; systemctl enable --now --quiet gitlab-registry-gc.timer; }
echo "  next GC: $(systemctl list-timers gitlab-registry-gc.timer --no-legend 2>/dev/null | awk '{print $1, $2, $3}')"
EOF

say "3. gitlab.rb: backup_keep_time 30 d, bundled Prometheus + Alertmanager off"
gl "sudo -n bash -s $CHECK_ONLY" <<'EOF'
CHECK=$1; RB=/etc/gitlab/gitlab.rb
if grep -q "Phase 22 retention" $RB; then echo "  ok   gitlab.rb retention block present"; exit 0; fi
echo "  ->   append retention block + gitlab-ctl reconfigure"
[ "$CHECK" = 1 ] && exit 0
cp -a $RB $RB.bak-$(date +%Y%m%d-%H%M)-retention
cat >> $RB <<'RB'

# --- Phase 22 retention (Dec 11 2026, home-lab-setup): Andrew's 30-day rule. Rollback: restore the .bak + reconfigure.
gitlab_rails["backup_keep_time"] = 2592000          # 30 days; GitLab default 0 = keep every backup forever
prometheus["enable"] = false                         # Prometheus on .188 scrapes the bundled exporters (Phase 22 Q6)
alertmanager["enable"] = false
RB
t0=$(date +%s); gitlab-ctl reconfigure > /tmp/p22-reconfigure-retention.log 2>&1; rc=$?
echo "  reconfigure rc=$rc in $(( $(date +%s) - t0 ))s: $(grep -E 'Infra Phase complete' /tmp/p22-reconfigure-retention.log | tail -1)"
gitlab-ctl status 2>/dev/null | grep -E "prometheus|alertmanager|node-exporter|postgres-exporter|redis-exporter|gitlab-exporter" | sed -E 's/\(pid [0-9]+\) //; s/; run: log.*//; s/^/  /'
EOF

say "4. remove the disabled bundled Prometheus/Alertmanager data"
gl "sudo -n bash -s $CHECK_ONLY" <<'EOF'
CHECK=$1
for d in /var/opt/gitlab/prometheus /var/opt/gitlab/alertmanager; do
  [ -d $d ] || { echo "  ok   $d absent"; continue; }
  if gitlab-ctl status 2>/dev/null | grep -qE "^run: $(basename $d):"; then echo "  SKIP $d — service still running"; continue; fi
  echo "  ->   remove $d ($(du -sh $d | cut -f1))"; [ "$CHECK" = 1 ] || rm -rf "$d"
done
df -h / | awk 'NR==2{print "  root fs: "$3" used / "$2" ("$5")"}'
EOF
