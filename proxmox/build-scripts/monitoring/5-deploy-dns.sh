#!/usr/bin/env bash
#
# 5-deploy-dns.sh — deploy/refresh the lab CoreDNS on vm-monitoring-1 (.188). Phase 23 B. Runs on .195 (tooling only).
# ONE instance: every lab server and Andrew's devices use .188 first and 8.8.8.8 as fallback (www/ubuntu/setup_lab_dns.sh).
# Nothing at runtime may depend on .195 — it is a VMware Desktop guest that is often paused (Andrew, Dec 11 2026;
# a second instance there was removed the same night).
# The config is baked into a local image (dns/Dockerfile). Edit dns/config/lab.hosts, then run this.
# Idempotent: an unchanged config rebuilds from cache and compose recreates nothing.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MON=agamache@192.168.1.188

# A local name hides the public one for every device using .188: refuse any name Route53 (via 8.8.8.8) also answers.
clash=""
for n in $(grep -vE '^\s*(#|$)' "$HERE/dns/config/lab.hosts" | awk '{for(i=2;i<=NF;i++) print $i}'); do
  [ -n "$(dig +short +time=2 +tries=1 "$n" @8.8.8.8 2>/dev/null)" ] && clash="$clash $n"
done
[ -z "$clash" ] || { echo "  FAIL these names also exist in public DNS (Route53) — remove them from lab.hosts:$clash"; exit 1; }
echo "  ok   no lab.hosts name exists in Route53"

check() {  # local-only name, Route53 name (through the forwarder), public name
  local a b c
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    a=$(dig +short +time=1 +tries=1 vm-monitoring-1.gothamtechnologies.com @192.168.1.188 2>/dev/null | head -1) || true
    [ "$a" = 192.168.1.188 ] && break; sleep 1
  done
  b=$(dig +short +time=2 +tries=1 monitor.gothamtechnologies.com @192.168.1.188 | head -1)
  c=$(dig +short +time=2 +tries=1 www.google.com @192.168.1.188 | tail -1)
  printf '  @192.168.1.188  vm-monitoring-1. -> %-15s monitor. -> %-15s www.google.com -> %s\n' "${a:-FAIL}" "${b:-FAIL}" "${c:-FAIL}"
  [ "$a" = 192.168.1.188 ] && [ "$b" = 192.168.1.188 ] && [ -n "$c" ]
}

ssh -o BatchMode=yes "$MON" 'sudo install -d -m 0755 /opt/coredns'
rsync -rlpt --delete --checksum --rsync-path="sudo rsync" "$HERE/dns/" "$MON:/opt/coredns/"
ssh -o BatchMode=yes "$MON" 'cd /opt/coredns && sudo DNS_IP=192.168.1.188 docker compose up -d --build --quiet-pull 2>&1 | grep -E "Recreat|Creat|Start|rror" | sed "s/^/  /"' || true
check || { echo "  FAIL — lab DNS not answering; servers fall back to 8.8.8.8 meanwhile"; exit 1; }
