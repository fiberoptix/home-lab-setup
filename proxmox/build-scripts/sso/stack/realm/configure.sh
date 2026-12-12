#!/usr/bin/env bash
#
# configure.sh — realm "lab" as code (Phase 23 C). Runs ON vm-sso-1 as root, called by ../../3-configure-realm.sh.
# Idempotent: creates what is missing, re-applies settings and client redirect URIs, never resets a user password.
# Client secrets are written to /opt/sso/secrets/clients/<clientId>.secret (0600) for the caller to hand over.
set -euo pipefail
: "${KC_ADMIN_USER:?}" "${KC_ADMIN_PASS:?}" "${KC_USER_PASS:?}"
R=lab
kc()  { docker exec -i keycloak /opt/keycloak/bin/kcadm.sh "$@" --config /tmp/kcadm.config; }
say() { printf '  %-4s %s\n' "$1" "$2"; }
csv() { kc get "$@" --format csv --noquotes 2>/dev/null; }

kc config credentials --server http://localhost:8080 --realm master --user "$KC_ADMIN_USER" --password "$KC_ADMIN_PASS" >/dev/null

# ── realm ────────────────────────────────────────────────────────
if csv realms/$R --fields realm | grep -qx $R; then say ok "realm $R"; else kc create realms -s realm=$R -s enabled=true; say did "realm $R"; fi
kc update realms/$R -s displayName="Gotham Lab" -s sslRequired=external -s bruteForceProtected=true \
  -s registrationAllowed=false -s loginWithEmailAllowed=true -s rememberMe=true \
  -s ssoSessionIdleTimeout=28800 -s ssoSessionMaxLifespan=86400 \
  -s ssoSessionIdleTimeoutRememberMe=604800 -s ssoSessionMaxLifespanRememberMe=2592000
say ok "realm settings (brute-force protection, 8 h idle / 24 h max, remember-me 7 d / 30 d)"
# login events: kept 30 days in Keycloak (admin UI -> Events), logged by jboss-logging (-> Fluent Bit -> OpenSearch),
# counted in keycloak_user_events_total (Prometheus)
kc update realms/$R -s eventsEnabled=true -s eventsExpiration=2592000 -s 'eventsListeners=["jboss-logging"]' \
  -s adminEventsEnabled=true -s adminEventsDetailsEnabled=false
say ok "events: user + admin events stored 30 d, jboss-logging listener"

# ── "groups" claim for every client ──────────────────────────────
sid() { csv client-scopes -r $R --fields id,name | awk -F, '$2=="groups"{print $1}'; }
if [ -z "$(sid)" ]; then
  kc create client-scopes -r $R -f - >/dev/null <<'J'
{"name":"groups","protocol":"openid-connect",
 "attributes":{"include.in.token.scope":"true","display.on.consent.screen":"false"},
 "protocolMappers":[{"name":"groups","protocol":"openid-connect","protocolMapper":"oidc-group-membership-mapper",
   "config":{"claim.name":"groups","full.path":"false","id.token.claim":"true","access.token.claim":"true",
             "userinfo.token.claim":"true","introspection.token.claim":"true"}}]}
J
  say did "client scope 'groups' (claim groups[] = group names)"
else say ok "client scope 'groups'"; fi
kc update realms/$R/default-default-client-scopes/"$(sid)" >/dev/null 2>&1 || true

# ── groups + user ────────────────────────────────────────────────
gid() { csv groups -r $R -q search="$1" -q exact=true --fields id,name | awk -F, -v n="$1" '$2==n{print $1}'; }
for g in lab-admins lab-viewers; do
  if [ -n "$(gid $g)" ]; then say ok "group $g"; else kc create groups -r $R -s name=$g >/dev/null; say did "group $g"; fi
done
uid() { csv users -r $R -q username=andrew -q exact=true --fields id; }
if [ -z "$(uid)" ]; then
  kc create users -r $R -s username=andrew -s enabled=true -s email=andrew.gamache@gmail.com -s emailVerified=true \
    -s firstName=Andrew -s lastName=Gamache >/dev/null
  kc set-password -r $R --username andrew --new-password "$KC_USER_PASS"
  say did "user andrew"
else say ok "user andrew (password untouched)"; fi
kc update users/"$(uid)"/groups/"$(gid lab-admins)" -r $R -s realm=$R -s userId="$(uid)" -s groupId="$(gid lab-admins)" -n
say ok "andrew ∈ lab-admins"

# ── clients ──────────────────────────────────────────────────────
# client <clientId> <base url> <pkce: S256|none> <redirect uri>...
client() {
  local cid=$1 base=$2 pkce=$3; shift 3
  local ru id body
  ru=$(printf '"%s",' "$@"); ru="[${ru%,}]"
  [ "$pkce" = none ] && pkce=""
  body=$(cat <<J
{"clientId":"$cid","name":"$cid","enabled":true,"protocol":"openid-connect","publicClient":false,
 "clientAuthenticatorType":"client-secret","standardFlowEnabled":true,"directAccessGrantsEnabled":false,
 "implicitFlowEnabled":false,"serviceAccountsEnabled":false,"frontchannelLogout":true,
 "rootUrl":"$base","baseUrl":"$base","redirectUris":$ru,"webOrigins":["+"],
 "attributes":{"pkce.code.challenge.method":"$pkce","post.logout.redirect.uris":"$base*"}}
J
)
  id=$(csv clients -r $R -q clientId="$cid" --fields id)
  if [ -z "$id" ]; then
    echo "$body" | kc create clients -r $R -f - >/dev/null
    id=$(csv clients -r $R -q clientId="$cid" --fields id); say did "client $cid"
  else
    echo "$body" | kc update clients/"$id" -r $R -f -; say ok "client $cid (settings re-applied)"
  fi
  install -d -m 700 /opt/sso/secrets/clients
  csv clients/"$id"/client-secret -r $R --fields value | install -m 600 /dev/stdin /opt/sso/secrets/clients/"$cid".secret
}

client grafana https://grafana.gothamtechnologies.com/ S256 "https://grafana.gothamtechnologies.com/login/generic_oauth"
client opensearch-dashboards https://logs.gothamtechnologies.com/ none "https://logs.gothamtechnologies.com/auth/openid/login"   # security plugin: no PKCE
# PVE redirects to the origin the browser used (no path)
client proxmox https://pve.gothamtechnologies.com/ none "https://pve.gothamtechnologies.com*" \
  "https://192.168.1.150:8006*" "https://proxmox.gothamtechnologies.com:8006*"
client gitlab http://gitlab.gothamtechnologies.com/ S256 "http://gitlab.gothamtechnologies.com/users/auth/openid_connect/callback"
client rancher https://rancher.gothamtechnologies.com/ none "https://rancher.gothamtechnologies.com/verify-auth"
client portainer https://portainer.gothamtechnologies.com/ none "https://portainer.gothamtechnologies.com*"

# ── SAML client: SonarQube Community has SAML built in but no OIDC ──
SQ=https://sonar.gothamtechnologies.com
sq_body=$(cat <<J
{"clientId":"sonarqube","name":"sonarqube","protocol":"saml","enabled":true,"frontchannelLogout":true,
 "rootUrl":"$SQ","baseUrl":"/","redirectUris":["$SQ/oauth2/callback/saml"],
 "attributes":{"saml.assertion.signature":"true","saml.server.signature":"true","saml.client.signature":"false",
   "saml.force.post.binding":"true","saml.authnstatement":"true","saml_name_id_format":"username",
   "saml.signature.algorithm":"RSA_SHA256","saml_assertion_consumer_url_post":"$SQ/oauth2/callback/saml"}}
J
)
id=$(csv clients -r $R -q clientId=sonarqube --fields id)
if [ -z "$id" ]; then echo "$sq_body" | kc create clients -r $R -f - >/dev/null; id=$(csv clients -r $R -q clientId=sonarqube --fields id); say did "client sonarqube (SAML)"
else echo "$sq_body" | kc update clients/"$id" -r $R -f -; say ok "client sonarqube (SAML, settings re-applied)"; fi
have=$(csv clients/"$id"/protocol-mappers/models -r $R --fields name)
sq_mapper() { # name mapper-type json-config
  grep -qx "$1" <<<"$have" && return
  echo "{\"name\":\"$1\",\"protocol\":\"saml\",\"protocolMapper\":\"$2\",\"config\":$3}" | kc create clients/"$id"/protocol-mappers/models -r $R -f - >/dev/null
  say did "  sonarqube mapper $1"
}
sq_mapper login  saml-user-property-mapper '{"user.attribute":"username","attribute.name":"login","attribute.nameformat":"Basic"}'
sq_mapper email  saml-user-property-mapper '{"user.attribute":"email","attribute.name":"email","attribute.nameformat":"Basic"}'
sq_mapper name   saml-user-property-mapper '{"user.attribute":"firstName","attribute.name":"name","attribute.nameformat":"Basic"}'
sq_mapper groups saml-group-membership-mapper '{"attribute.name":"groups","single":"true","full.path":"false","attribute.nameformat":"Basic"}'
