#!/usr/bin/env bash
#
# 5-deploy-dns.sh — deploy/refresh the two CoreDNS instances (Phase 23 B). Runs on .195.
#   dns1 = vm-monitoring-1 .188  (build context synced to /opt/coredns)
#   dns2 = this workstation .195 (built straight from the repo checkout: nothing written outside the project on .195)
# The config is baked into a local image (dns/Dockerfile), so neither instance depends on the NAS at runtime.
# One server at a time: dns2 is only touched after dns1 answers again, so the house never loses both.
# Idempotent: an unchanged config rebuilds from cache and compose recreates nothing.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MON=agamache@192.168.1.188

check() {  # $1 = server IP; lab name, F16 name, public name
  local a b c
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    a=$(dig +short +time=1 +tries=1 pve.lab.gothamtechnologies.com @"$1" 2>/dev/null | head -1) || true
    [ "$a" = 192.168.1.150 ] && break; sleep 1
  done
  b=$(dig +short +time=2 +tries=1 monitor.gothamtechnologies.com @"$1" | head -1)
  c=$(dig +short +time=2 +tries=1 www.google.com @"$1" | tail -1)
  printf '  @%-14s pve.lab -> %-15s monitor. -> %-15s www.google.com -> %s\n' "$1" "${a:-FAIL}" "${b:-FAIL}" "${c:-FAIL}"
  [ "$a" = 192.168.1.150 ] && [ "$b" = 192.168.1.188 ] && [ -n "$c" ]
}

echo "== dns1 (.188)"
ssh -o BatchMode=yes "$MON" 'sudo install -d -m 0755 /opt/coredns'
rsync -rlpt --delete --checksum --rsync-path="sudo rsync" "$HERE/dns/" "$MON:/opt/coredns/"
ssh -o BatchMode=yes "$MON" 'cd /opt/coredns && sudo DNS_IP=192.168.1.188 docker compose up -d --build --quiet-pull 2>&1 | grep -E "Recreat|Creat|Start|rror" | sed "s/^/  /"' || true
check 192.168.1.188 || { echo "  dns1 FAILED — dns2 left untouched"; exit 1; }

echo "== dns2 (.195, from the repo)"
( cd "$HERE/dns" && sudo DNS_IP=192.168.1.195 docker compose up -d --build --quiet-pull 2>&1 | grep -E "Recreat|Creat|Start|rror" | sed 's/^/  /' ) || true
check 192.168.1.195 || { echo "  dns2 FAILED"; exit 1; }
