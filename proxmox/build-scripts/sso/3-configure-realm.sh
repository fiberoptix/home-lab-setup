#!/usr/bin/env bash
#
# 3-configure-realm.sh — apply realm "lab" (stack/realm/configure.sh) and hand each client secret to its app host.
# Phase 23 C. Runs on .195 after 2-deploy-keycloak.sh (which syncs stack/realm/ to /opt/sso/realm/). Idempotent.
# Secrets travel host-to-host through a pipe; they are never printed and never stored on .195.
set -euo pipefail
SSO=agamache@192.168.1.189
REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
pw() { awk -F'`' -v k="$1" '$0 ~ "^- "k":" {print $2; exit}' "$REPO/PASSWORDS.md"; }
ADMIN_PASS=$(pw KC_ADMIN_PASSWORD); USER_PASS=$(pw KC_ANDREW_PASSWORD)
[ -n "$ADMIN_PASS" ] && [ -n "$USER_PASS" ] || { echo "KC_*_PASSWORD missing from PASSWORDS.md § SSO — Keycloak" >&2; exit 1; }

ssh -n -o BatchMode=yes "$SSO" "sudo KC_ADMIN_USER=admin KC_ADMIN_PASS='$ADMIN_PASS' KC_USER_PASS='$USER_PASS' bash /opt/sso/realm/configure.sh"

# handoff <clientId> <ssh target> <destination file on that host> <owner uid the app reads it as>
handoff() {
  local want have
  want=$(ssh -n "$SSO" "sudo sha256sum /opt/sso/secrets/clients/$1.secret | cut -c1-64")
  have=$(ssh -n "$2" "sudo sha256sum $3 2>/dev/null | cut -c1-64" || true)
  if [ "$want" = "$have" ]; then
    ssh -n "$2" "sudo chown $4:0 $3"; printf '  ok   %s secret already on %s\n' "$1" "$2"; return
  fi
  ssh -n "$SSO" "sudo cat /opt/sso/secrets/clients/$1.secret" | ssh "$2" "sudo install -m 600 -o $4 -g 0 /dev/stdin $3"
  printf '  did  %s secret -> %s:%s\n' "$1" "$2" "$3"
}
handoff grafana agamache@192.168.1.188 /opt/monitoring/secrets/grafana_oauth_client_secret 472   # grafana container uid
