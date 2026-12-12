#!/usr/bin/env bash
#
# 4-setup-logpull-184.sh — PULL .184's logs into vm-monitoring-1 without .184 ever connecting to the LAN.
# Runs on .195. Phase 22 (Andrew, Dec 11 2026, Q11: "pull").
#
#   .184  Fluent Bit (setup_fluentbit.sh --mode export, --network none) -> /var/log/lab-export/lab-export.jsonl
#   .184  user `logpull`: no password, ONE key, forced command `rrsync -ro /var/log/lab-export/`
#         + restrict (no pty, no forwarding, no agent) — the key can read that directory and nothing else
#   .150  184.fw: IN ACCEPT -source .188 tcp/22   (OUT rules untouched: the DMZ property holds)
#   .188  logpull-vm-www-1.timer every 60 s: rsync -> /srv/logpull/vm-www-1/ ; its Fluent Bit
#         (--pulled /srv/logpull) ships the already-enriched lines to OpenSearch
#
# Idempotent. Firewall change is guarded by a 5-minute auto-rollback, cancelled only after checks pass.
set -euo pipefail
MON=agamache@192.168.1.188
WWW=agamache@192.168.1.184
PVE=root@192.168.1.150
mon() { ssh -o BatchMode=yes "$MON" "$@"; }
www() { ssh -o BatchMode=yes "$WWW" "$@"; }
pve() { ssh -o BatchMode=yes "$PVE" "$@"; }
say() { printf '\n\033[1m━━━ %s\033[0m\n' "$*"; }

say "1. key on vm-monitoring-1 (root)"
mon 'sudo test -f /root/.ssh/logpull_ed25519 || sudo ssh-keygen -q -t ed25519 -N "" -C "logpull@vm-monitoring-1 (Phase 22)" -f /root/.ssh/logpull_ed25519; echo "  key: $(sudo ssh-keygen -lf /root/.ssh/logpull_ed25519.pub)"'
PUB=$(mon 'sudo cat /root/.ssh/logpull_ed25519.pub')

say "2. restricted user on vm-www-1"
www "sudo bash -s" <<EOF
set -e
id logpull >/dev/null 2>&1 || useradd --system --create-home --home-dir /var/lib/logpull --shell /bin/sh logpull
passwd -l logpull >/dev/null 2>&1 || true
install -d -m 0700 -o logpull -g logpull /var/lib/logpull/.ssh
LINE='restrict,command="/usr/bin/rrsync -ro /var/log/lab-export/" $PUB'
printf '%s\n' "\$LINE" > /var/lib/logpull/.ssh/authorized_keys
chown logpull:logpull /var/lib/logpull/.ssh/authorized_keys; chmod 600 /var/lib/logpull/.ssh/authorized_keys
# Linger: keep logpull's systemd user manager running. Without it EVERY 60-s pull started + stopped user@995.service
# (~100 journal lines per pull, ~190k/day — half the lab's log volume, measured Dec 11). Undo: loginctl disable-linger logpull
loginctl enable-linger logpull
echo "  logpull: \$(id logpull), key restricted to rrsync -ro /var/log/lab-export/"
EOF

say "3. 184.fw: SSH from .188 (rollback armed first)"
pve 'set -e; F=/etc/pve/firewall/184.fw
if grep -q "source 192.168.1.188 -p tcp -dport 22" $F; then echo "  rule present"; exit 0; fi
B=/root/184.fw.bak-$(date +%Y%m%d-%H%M%S)-logpull; cp -a $F $B
systemd-run --quiet --unit=p22-184fw-logpull-rollback --on-active=300 /bin/sh -c "cp -a $B $F && pve-firewall restart && logger p22-184fw-logpull-ROLLED-BACK"
python3 - "$F" <<PY
import sys
p=sys.argv[1]; s=open(p).read()
a="IN ACCEPT -source 192.168.1.150 -p tcp -dport 22 # SSH: Proxmox host\n"
assert a in s
r="IN ACCEPT -source 192.168.1.188 -p tcp -dport 22 # SSH: vm-monitoring-1 log pull (user logpull, rrsync -ro only) - Phase 22\n"
open(p,"w").write(s.replace(a, a+r))
PY
pve-firewall compile >/dev/null && pve-firewall restart && echo "  rule added; ROLLBACK ARMED (5 min)"'

say "4. pull timer on vm-monitoring-1"
mon 'sudo bash -s' <<'EOF'
set -e
install -d -m 0755 /srv/logpull/vm-www-1
ssh-keygen -F 192.168.1.184 -f /root/.ssh/known_hosts >/dev/null 2>&1 || ssh-keyscan -t ed25519 192.168.1.184 2>/dev/null >> /root/.ssh/known_hosts
cat > /etc/systemd/system/logpull-vm-www-1.service <<'U'
# Phase 22: pull vm-www-1 (.184, DMZ) log export. Read-only rrsync key; .184 never connects out.
[Unit]
Description=Pull vm-www-1 log export (Phase 22)
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/bin/rsync -rt --inplace --timeout=30 -e "ssh -i /root/.ssh/logpull_ed25519 -o BatchMode=yes -o ConnectTimeout=10" logpull@192.168.1.184: /srv/logpull/vm-www-1/
# freshness for Prometheus (alert LogPullStale): only written when the rsync above succeeded
ExecStartPost=/bin/sh -c 'f=/var/lib/node_exporter/textfile/logpull.prom; printf "# TYPE logpull_last_success_timestamp_seconds gauge\\nlogpull_last_success_timestamp_seconds{source=\\"vm-www-1\\"} %%s\\n" "$(date +%%s)" > $f.tmp && mv $f.tmp $f'
U
cat > /etc/systemd/system/logpull-vm-www-1.timer <<'U'
[Unit]
Description=Every minute: pull vm-www-1 log export (Phase 22)

[Timer]
OnBootSec=2min
OnUnitActiveSec=60s
AccuracySec=5s

[Install]
WantedBy=timers.target
U
systemctl daemon-reload
systemctl enable --now --quiet logpull-vm-www-1.timer
systemctl start logpull-vm-www-1.service
ls -l /srv/logpull/vm-www-1/ | sed 's/^/  /'
EOF

say "5. checks (rollback still armed)"
printf '  key cannot get a shell (expect rrsync refusal): '
mon 'sudo ssh -i /root/.ssh/logpull_ed25519 -o BatchMode=yes logpull@192.168.1.184 "id" 2>&1 | head -1'
printf '  key cannot write (expect refusal):              '
mon 'echo x | sudo tee /tmp/p22w >/dev/null; sudo rsync -e "ssh -i /root/.ssh/logpull_ed25519 -o BatchMode=yes" /tmp/p22w logpull@192.168.1.184: 2>&1 | head -1'
printf '  admin SSH .195 -> .184 still works:            '; www 'echo ok'
printf '  .184 -> LAN still blocked:                     '
www 'curl -s -o /dev/null -m 4 http://192.168.1.188:9200/ && echo "OPEN (BAD)" || echo "blocked"'
printf '  public site:                                    '
mon 'curl -s -o /dev/null -m 8 -w "%{http_code}\n" https://cap.gothamtechnologies.com/'
pve 'systemctl stop p22-184fw-logpull-rollback.timer 2>/dev/null && echo "  rollback timer cancelled" || true'
