#!/bin/bash
#
# setup_lab_dns.sh - let a lab server resolve the lab names via CoreDNS on vm-edge-1 (.190), keeping its own 8.8.8.8 alongside.
#
# Usage (two steps, never curl | bash):
#   wget http://192.168.1.195/ubuntu/setup_lab_dns.sh
#   sudo bash setup_lab_dns.sh            # converge
#   sudo bash setup_lab_dns.sh --check    # report only, change nothing
#   sudo bash setup_lab_dns.sh --remove   # back to the link servers only
#
# Phase 23 B (Dec 11, 2026). Idempotent: a second run reports "0 changes".
#
# HOW: one systemd-resolved drop-in, DNS=192.168.1.190 as the GLOBAL server; the link keeps its servers (8.8.8.8 from
# netplan / NetworkManager, untouched). resolved sends each query to both and returns the first SUCCESSFUL answer, so:
#   - local-only names (lab.hosts, sites) -> answered by .190 (8.8.8.8's NXDOMAIN does not win)
#   - public names                  -> whichever answers first (same answer)
#   - .190 down                     -> public names still resolve with no timeout; only lab names fail
#   - .190 back                     -> lab names work again at once (no "stuck on the fallback" as with a server list)
# Proven on .180 with CoreDNS stopped (Dec 11; then on .188, moved to vm-edge-1 the same night). Same file on NetworkManager and networkd hosts; no netplan edits.
# Docker: NEW containers get "nameserver 192.168.1.190 / 8.8.8.8" (glibc tries them in order); running ones keep theirs.
#
# ⛔ Not for .184 (DMZ: cannot reach the LAN), .186 (frozen), .201-.205 (CKA, c03 reset point), .195 (workstation:
#    nothing may depend on it, and nothing on it is changed by agents), or the PVE host .150 (Debian, plain resolv.conf).
set -euo pipefail
F=/etc/systemd/resolved.conf.d/lab-dns.conf
WANT=$'# setup_lab_dns.sh (Phase 23): lab CoreDNS (vm-edge-1) as the global server; link servers (8.8.8.8) stay as the fallback.\n[Resolve]\nDNS=192.168.1.190'
MODE=apply; case "${1:-}" in --check) MODE=check;; --remove) MODE=remove;; esac
[ "$(id -u)" -eq 0 ] || { echo "run with sudo"; exit 1; }
case " $(hostname -I) " in
  *" 192.168.1.184 "*|*" 192.168.1.186 "*|*" 192.168.1.195 "*|*" 192.168.1.20"[1-5]" "*) echo "refusing on this host (see header)"; exit 1;;
esac

show() {
  resolvectl status | awk '/^Global/{s="global"} /^Link [0-9]+ \(/{s=$3} /DNS Servers:/{sub(/.*DNS Servers: */,""); print "  " s ": " $0}' \
    | grep -vE "\((docker|br-|veth)" | head -3
  for n in vm-edge-1.gothamtechnologies.com grafana.gothamtechnologies.com www.google.com; do
    printf '  %-34s %s\n' "$n" "$(getent ahostsv4 "$n" | awk '{print $1; exit}')"
  done
}

if [ "$MODE" = remove ]; then
  [ -f "$F" ] && { rm -f "$F"; systemctl restart systemd-resolved; echo "  did  removed $F"; } || echo "  ok   nothing to remove"
  show; exit 0
fi
if [ -f "$F" ] && [ "$(cat "$F")" = "$WANT" ] && resolvectl status | sed -n '/^Global/,/^Link/p' | grep -q "DNS Servers: 192.168.1.190"; then
  echo "  ok   global DNS 192.168.1.190 (+ link fallback) - 0 changes"; show; exit 0
fi
[ "$MODE" = check ] && { echo "  --check: would write $F (global DNS=192.168.1.190) and restart systemd-resolved"; show; exit 0; }
install -d /etc/systemd/resolved.conf.d
printf '%s\n' "$WANT" > "$F"
systemctl restart systemd-resolved
sleep 1
echo "  did  $F written, systemd-resolved restarted"
show
