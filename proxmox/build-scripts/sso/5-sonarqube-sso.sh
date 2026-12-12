#!/usr/bin/env bash
#
# 5-sonarqube-sso.sh — SonarQube Community (.183) login via Keycloak SAML (client "sonarqube"). Phase 23 C. Runs on .195.
# SonarQube syncs the SAML "groups" attribute into SonarQube groups OF THE SAME NAME: lab-admins gets global Administer,
# lab-viewers is login-only. The local admin form keeps working (break-glass). Idempotent.
# Needs: 3-configure-realm.sh first; PASSWORDS.md § SonarQube Web Interface (admin password).
set -euo pipefail
REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
SQ=http://192.168.1.183:9000                 # admin API (direct)
SQ_URL=https://sonar.gothamtechnologies.com   # what users and Keycloak see (edge proxy)
KC=https://sso.gothamtechnologies.com/realms/lab
SP=$(awk -F'|' '/^## SonarQube Web Interface/{f=1} f&&/\*\*Password\*\*/{gsub(/ /,"",$3); print $3; exit}' "$REPO/PASSWORDS.md")
[ -n "$SP" ] || { echo "SonarQube admin password missing from PASSWORDS.md" >&2; exit 1; }
api() { curl -sf -u "admin:$SP" "$@"; }

# realm signing certificate (public) — what SonarQube verifies the SAML response with
CERT=$(ssh -n agamache@192.168.1.189 "sudo docker exec keycloak /opt/keycloak/bin/kcadm.sh get keys -r lab --config /tmp/kcadm.config" \
  | python3 -c 'import sys,json; k=[k for k in json.load(sys.stdin)["keys"] if k.get("algorithm")=="RS256" and k.get("use")=="SIG" and k.get("status")=="ACTIVE"]; print(k[0]["certificate"])')
[ -n "$CERT" ] || { echo "  FAIL no RS256 signing cert in realm lab"; exit 1; }

set_kv() { api -X POST "$SQ/api/settings/set" --data-urlencode "key=$1" --data-urlencode "value=$2" >/dev/null && printf '  ok   %s\n' "$1"; }
set_kv sonar.core.serverBaseURL "$SQ_URL"
set_kv sonar.auth.saml.applicationId sonarqube
set_kv sonar.auth.saml.providerName "Gotham Lab SSO"
set_kv sonar.auth.saml.providerId "$KC"
set_kv sonar.auth.saml.loginUrl "$KC/protocol/saml"
set_kv sonar.auth.saml.certificate.secured "$CERT"
set_kv sonar.auth.saml.user.login login
set_kv sonar.auth.saml.user.name name
set_kv sonar.auth.saml.user.email email
set_kv sonar.auth.saml.group.name groups
set_kv sonar.auth.saml.signature.enabled false
set_kv sonar.auth.saml.enabled true

for g in lab-admins lab-viewers; do
  if api "$SQ/api/user_groups/search?q=$g" | python3 -c 'import sys,json; sys.exit(0 if any(x["name"]==sys.argv[1] for x in json.load(sys.stdin)["groups"]) else 1)' "$g"; then
    echo "  ok   group $g"
  else api -X POST "$SQ/api/user_groups/create" --data-urlencode "name=$g" --data-urlencode "description=Keycloak group $g (Phase 23 C)" >/dev/null; echo "  did  group $g"; fi
done
api -X POST "$SQ/api/permissions/add_group" --data-urlencode groupName=lab-admins --data-urlencode permission=admin >/dev/null
echo "  ok   lab-admins has global Administer"
