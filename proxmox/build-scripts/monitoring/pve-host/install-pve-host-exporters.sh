#!/bin/bash
#
# install-pve-host-exporters.sh — PVE host (.150) side of Phase 22. Run AS ROOT ON THE HOST.
#   1. node_exporter            (www/ubuntu/setup_node_exporter.sh — same script as every VM)
#   2. zpool textfile collector (zpool-textfile.sh + 1-minute timer)
#   3. smartctl_exporter 0.15.0 (:9633, NVMe health/wear/temperature)
#   4. host.fw: allow ONLY .188 to reach 9100 + 9633   (guarded by an auto-rollback timer)
#
# Idempotent; --check reports and changes nothing.
# Copy this directory to the host (scp -r pve-host root@192.168.1.150:/root/p22-pve-host) and run
#   bash /root/p22-pve-host/install-pve-host-exporters.sh [--check]
#
# 🚨 host.fw: PVE's built-in management rules (22/8006 from the local network) are generated
#    regardless of this file, so adding [RULES] cannot lock us out by itself — but a typo in a
#    firewall file is exactly the kind of thing to never trust. The script arms a 5-minute
#    rollback timer BEFORE writing, and the operator cancels it only after a NEW ssh session and
#    :8006 both work from .195:   systemctl stop p22-hostfw-rollback.timer
#
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
CHECK_ONLY=0; [ "${1:-}" = "--check" ] && CHECK_ONLY=1
[ "$EUID" -eq 0 ] || { echo "run as root"; exit 1; }
CHANGES=0
ok()   { printf '  ok   %s\n' "$*"; }
need() { printf '  ->   %s\n' "$*"; CHANGES=$((CHANGES+1)); }
die()  { printf '  FAIL %s\n' "$*" >&2; exit 1; }

SMART_VER=0.15.0
SMART_BIN=/usr/local/bin/smartctl_exporter
SMART_UNIT=/etc/systemd/system/smartctl_exporter.service
SMART_URL="https://github.com/prometheus-community/smartctl_exporter/releases/download/v${SMART_VER}"
SMART_TGZ="smartctl_exporter-${SMART_VER}.linux-amd64.tar.gz"
HOSTFW=/etc/pve/nodes/$(hostname)/host.fw
MON_IP=192.168.1.188

echo "== 1. node_exporter =="
if [ "$CHECK_ONLY" -eq 1 ]; then bash "$HERE/setup_node_exporter.sh" --check | tail -1
else bash "$HERE/setup_node_exporter.sh" | tail -2; fi

echo "== 2. zpool textfile collector =="
install_file() {  # src dst mode
    if [ -f "$2" ] && cmp -s "$1" "$2"; then ok "$2 current"; else
        need "install $2"; [ "$CHECK_ONLY" -eq 1 ] || install -m "$3" "$1" "$2"; fi
}
install_file "$HERE/zpool-textfile.sh"      /usr/local/sbin/zpool-textfile.sh          0755
install_file "$HERE/zpool-textfile.service" /etc/systemd/system/zpool-textfile.service 0644
install_file "$HERE/zpool-textfile.timer"   /etc/systemd/system/zpool-textfile.timer   0644
if [ "$CHECK_ONLY" -eq 0 ]; then
    systemctl daemon-reload
    systemctl enable --now --quiet zpool-textfile.timer
    systemctl start zpool-textfile.service
    grep -q '^zfs_pool_capacity_percent{pool="vm-critical"}' /var/lib/node_exporter/textfile/zpool.prom \
        && ok "zpool.prom: $(grep '^zfs_pool_capacity_percent' /var/lib/node_exporter/textfile/zpool.prom | tr '\n' ' ')" \
        || die "zpool.prom not written"
else
    systemctl is-active --quiet zpool-textfile.timer && ok "timer active" || need "enable timer"
fi

echo "== 2b. backup age textfile collector (Phase 23: alert BackupStale) =="
install_file "$HERE/backup-textfile.sh"      /usr/local/bin/backup-textfile.sh           0755
install_file "$HERE/backup-textfile.service" /etc/systemd/system/backup-textfile.service 0644
install_file "$HERE/backup-textfile.timer"   /etc/systemd/system/backup-textfile.timer   0644
if [ "$CHECK_ONLY" -eq 0 ]; then
    systemctl daemon-reload
    systemctl enable --now --quiet backup-textfile.timer
    systemctl start backup-textfile.service
    grep -q '^lab_backup_last_success_timestamp_seconds' /var/lib/node_exporter/textfile/vzdump.prom \
        && ok "vzdump.prom: $(grep -c '^lab_backup_last_success' /var/lib/node_exporter/textfile/vzdump.prom) VM(s)" \
        || die "vzdump.prom not written"
else
    systemctl is-active --quiet backup-textfile.timer && ok "timer active" || need "enable timer"
fi

echo "== 3. smartctl_exporter $SMART_VER =="
HAVE=$([ -x "$SMART_BIN" ] && "$SMART_BIN" --version 2>&1 | grep -oE 'version [0-9.]+' | awk '{print $2}' || true)
if [ "$HAVE" = "$SMART_VER" ]; then ok "binary $SMART_VER"; else
    need "binary ${HAVE:-absent} -> $SMART_VER"
    if [ "$CHECK_ONLY" -eq 0 ]; then
        T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
        curl -fsSL -o "$T/$SMART_TGZ" "$SMART_URL/$SMART_TGZ"
        curl -fsSL -o "$T/sha256sums.txt" "$SMART_URL/sha256sums.txt"
        (cd "$T" && grep " $SMART_TGZ\$" sha256sums.txt | sha256sum -c --quiet -) || die "sha256 mismatch"
        tar -xzf "$T/$SMART_TGZ" -C "$T"
        install -m 0755 "$T/smartctl_exporter-${SMART_VER}.linux-amd64/smartctl_exporter" "$SMART_BIN"
    fi
fi
install_file "$HERE/smartctl_exporter.service" "$SMART_UNIT" 0644
if [ "$CHECK_ONLY" -eq 0 ]; then
    systemctl daemon-reload
    systemctl enable --quiet smartctl_exporter
    systemctl restart smartctl_exporter
    for _ in $(seq 1 15); do curl -fs http://127.0.0.1:9633/metrics -o /dev/null 2>/dev/null && break; sleep 1; done
    N=$(curl -fs http://127.0.0.1:9633/metrics | grep -c '^smartctl_device{' || true)
    [ "$N" -ge 1 ] && ok "smartctl_exporter sees $N device(s)" || die "smartctl_exporter sees no devices"
fi

echo "== 4. host firewall: $HOSTFW =="
WANT_FW=$(cat <<EOF
# Managed by proxmox/build-scripts/monitoring/pve-host/install-pve-host-exporters.sh (Phase 22, Dec 11 2026).
# PVE's built-in management rules (SSH/8006 from the local network) still apply; these only ADD.
[RULES]

IN ACCEPT -source $MON_IP -p tcp -dport 9100 -log nolog # node_exporter -> Prometheus on vm-monitoring-1
IN ACCEPT -source $MON_IP -p tcp -dport 9633 -log nolog # smartctl_exporter -> Prometheus on vm-monitoring-1
IN ACCEPT -source $MON_IP -p tcp -dport 2020 -log nolog # Fluent Bit metrics (native, setup_fluentbit.sh --native) -> Prometheus
EOF
)
if [ -f "$HOSTFW" ] && [ "$(cat "$HOSTFW")" = "$WANT_FW" ]; then ok "host.fw current"; else
    need "write $HOSTFW"
    if [ "$CHECK_ONLY" -eq 0 ]; then
        [ -f "$HOSTFW" ] && cp -a "$HOSTFW" "/root/host.fw.bak-$(date +%Y%m%d-%H%M%S)"
        # arm the rollback FIRST
        systemctl stop p22-hostfw-rollback.timer 2>/dev/null || true
        systemd-run --quiet --unit=p22-hostfw-rollback --on-active=300 \
            /bin/sh -c "rm -f '$HOSTFW' && pve-firewall restart && logger 'p22: host.fw ROLLED BACK by timer'"
        printf '%s\n' "$WANT_FW" > "$HOSTFW"
        pve-firewall compile >/dev/null 2>&1 || die "pve-firewall compile failed (rollback timer will remove host.fw in 5 min)"
        pve-firewall restart
        ok "host.fw written; ROLLBACK ARMED: p22-hostfw-rollback.timer fires in 5 min unless stopped"
    fi
fi

echo "== $CHANGES change(s)$([ "$CHECK_ONLY" -eq 1 ] && echo ' needed (--check: nothing done)') =="
