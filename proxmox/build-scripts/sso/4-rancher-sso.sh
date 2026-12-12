#!/usr/bin/env bash
#
# 4-rancher-sso.sh — Rancher (.187) login via Keycloak (provider keycloakoidc). Phase 23 C. Runs on .195.
# Rancher only enables an auth provider through configureTest -> (browser login) -> testAndApply; this script does the
# browser part with curl as andrew, which LINKS andrew's Keycloak identity to the local `admin` user (Rancher design).
# The local admin password keeps working (break-glass). Access is restricted to lab-admins + lab-viewers.
# Idempotent: when keycloakoidc is already enabled it only re-applies the group role bindings.
# Needs: 3-configure-realm.sh run first (client "rancher"); PASSWORDS.md § Rancher + § SSO — Keycloak.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
SSO=agamache@192.168.1.189
U=https://rancher.gothamtechnologies.com
KC=https://sso.gothamtechnologies.com/realms/lab
RR="--resolve rancher.gothamtechnologies.com:443:192.168.1.187"     # .195 resolves via the router (F16)
KR="--resolve sso.gothamtechnologies.com:443:192.168.1.189"
pw() { awk -F'`' -v k="$1" '$0 ~ "^- "k":" {print $2; exit}' "$REPO/PASSWORDS.md"; }
RANCHER_PW=$(awk -F'`' '/^## Rancher Manager/{f=1} f&&/^- \*\*Password:\*\*/{print $2; exit}' "$REPO/PASSWORDS.md")
ANDREW_PW=$(pw KC_ANDREW_PASSWORD)
[ -n "$RANCHER_PW" ] && [ -n "$ANDREW_PW" ] || { echo "passwords missing from PASSWORDS.md" >&2; exit 1; }

TOK=$(curl -sk $RR -X POST "$U/v3-public/localProviders/local?action=login" -H 'content-type: application/json' \
  -d "$(python3 -c 'import json,sys; print(json.dumps({"username":"admin","password":sys.argv[1],"responseType":"token"}))' "$RANCHER_PW")" \
  | python3 -c 'import sys,json; print(json.load(sys.stdin).get("token",""))')
[ -n "$TOK" ] || { echo "  FAIL Rancher local admin login"; exit 1; }
api() { curl -sk $RR -H "Authorization: Bearer $TOK" -H 'content-type: application/json' "$@"; }

ENABLED=$(api "$U/v3/authConfigs/keycloakoidc" | python3 -c 'import sys,json; print(json.load(sys.stdin).get("enabled"))')
if [ "$ENABLED" = True ]; then
  echo "  ok   Rancher keycloakoidc already enabled"
else
  SECRET=$(ssh -n "$SSO" "sudo cat /opt/sso/secrets/clients/rancher.secret")
  CFG=$(python3 - "$SECRET" "$KC" "$U" <<'PY'
import json, sys
secret, kc, u = sys.argv[1:]
print(json.dumps({"type": "keyCloakOIDCConfig", "enabled": True, "accessMode": "restricted",
  "allowedPrincipalIds": ["keycloakoidc_group://lab-admins", "keycloakoidc_group://lab-viewers"],
  "clientId": "rancher", "clientSecret": secret, "issuer": kc,
  "authEndpoint": kc + "/protocol/openid-connect/auth", "tokenEndpoint": kc + "/protocol/openid-connect/token",
  "userInfoEndpoint": kc + "/protocol/openid-connect/userinfo", "jwksUrl": kc + "/protocol/openid-connect/certs",
  "endSessionEndpoint": kc + "/protocol/openid-connect/logout",
  "rancherUrl": u + "/verify-auth", "scope": "openid profile email", "groupsClaim": "groups", "pkceMethod": ""}))
PY
)
  unset SECRET
  A=$(api -X POST "$U/v3/keyCloakOIDCConfigs/keycloakoidc?action=configureTest" -d "$CFG" | python3 -c 'import sys,json; print(json.load(sys.stdin)["redirectUrl"])')
  echo "  ok   configureTest -> $(echo "$A" | cut -d'?' -f1)"
  # the Rancher UI appends scope + state to this URL itself; without scope=openid there is no id_token
  J=$(mktemp -d -p "$REPO/inventory_raw"); trap 'rm -rf "$J"' EXIT
  F=$(curl -s $KR -c "$J/c" -b "$J/c" "$A&scope=openid%20profile%20email&state=p23rancher" | grep -o 'action="[^"]*"' | head -1 | sed 's/action="//;s/"$//;s/&amp;/\&/g')
  C=$(curl -s $KR -c "$J/c" -b "$J/c" -o /dev/null -w '%{redirect_url}' --data-urlencode username=andrew --data-urlencode "password=$ANDREW_PW" "$F")
  CODE=$(python3 -c 'import sys,urllib.parse as u; print(u.parse_qs(u.urlparse(sys.argv[1]).query).get("code",[""])[0])' "$C")
  [ -n "$CODE" ] || { echo "  FAIL no code from Keycloak (redirect: ${C%%\?*})"; exit 1; }
  BODY=$(python3 -c 'import json,sys; print(json.dumps({"code": sys.argv[1], "enabled": True, "oidcConfig": json.loads(sys.argv[2])}))' "$CODE" "$CFG")
  R=$(api -X POST "$U/v3/keyCloakOIDCConfigs/keycloakoidc?action=testAndApply" -d "$BODY" -o /dev/null -w '%{http_code}')
  unset CFG BODY
  [ "$R" = 200 ] && echo "  did  keycloakoidc enabled (restricted to lab-admins, lab-viewers; local admin linked to andrew)" \
                 || { echo "  FAIL testAndApply HTTP $R"; exit 1; }
fi

# group -> global role (Rancher keeps these as GlobalRoleBindings)
for pair in admin:lab-admins user-base:lab-viewers; do
  role=${pair%%:*}; grp=keycloakoidc_group://${pair#*:}
  if api "$U/v3/globalRoleBindings?groupPrincipalId=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))' "$grp")&globalRoleId=$role" \
       | python3 -c 'import sys,json; sys.exit(0 if json.load(sys.stdin)["data"] else 1)'; then
    echo "  ok   global role $role <- $grp"
  else
    api -X POST "$U/v3/globalRoleBindings" -d "{\"globalRoleId\":\"$role\",\"groupPrincipalId\":\"$grp\"}" -o /dev/null -w '%{http_code}' | grep -q '^20' \
      && echo "  did  global role $role <- $grp" || echo "  FAIL global role $role <- $grp"
  fi
done
