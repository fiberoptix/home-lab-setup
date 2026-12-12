#!/usr/bin/env bash
#
# 2-deploy-keycloak.sh — deploy/refresh the SSO stack on vm-sso-1 (.189). Phase 23 C. Runs on .195.
#   stack/ -> /opt/sso (rsync; secrets/ and data/ never touched by rsync)
#   secrets: DB + bootstrap passwords generated ON the VM once; the AWS key (IAM user acme-dns-lab) is read from
#            PASSWORDS.md § "AWS ACME DNS-01" and piped over ssh — never echoed, never in git
#   then: compose up, wait for Keycloak ready, ensure the permanent master admin, report the served certificate.
# Idempotent. --check validates only.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
VM=agamache@192.168.1.189
DEST=/opt/sso
HOST=sso.gothamtechnologies.com
ADMIN_USER=admin
CHECK_ONLY=0; [ "${1:-}" = "--check" ] && CHECK_ONLY=1
pw() { awk -F'`' -v k="$1" '$0 ~ "^- "k":" {print $2; exit}' "$REPO/PASSWORDS.md"; }
ADMIN_PASS=$(pw KC_ADMIN_PASSWORD)
[ -n "$ADMIN_PASS" ] || { echo "KC_ADMIN_PASSWORD missing from PASSWORDS.md § SSO — Keycloak" >&2; exit 1; }

say()  { printf '\n\033[1m━━━ %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32mok\033[0m   %s\n' "$*"; }
did()  { printf '  \033[33mdid\033[0m  %s\n' "$*"; }
warn() { printf '  \033[33mwarn\033[0m %s\n' "$*"; }
die()  { printf '  \033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }
vm()   { ssh -o BatchMode=yes "$VM" "$@"; }

say "SYNC"
vm "sudo install -d -m 0755 $DEST $DEST/data $DEST/data/traefik && sudo install -d -m 0700 $DEST/secrets"
rsync -rlpt --delete --checksum --exclude=/secrets --exclude=/data --rsync-path="sudo rsync" "$HERE/stack/" "$VM:$DEST/"
ok "stack -> $DEST"

say "SECRETS"
vm "sudo bash -s" <<'EOF'
set -e; S=/opt/sso/secrets; umask 077
if [ ! -s $S/postgres.env ]; then
  P=$(openssl rand -hex 24); B=$(openssl rand -hex 24)
  printf 'POSTGRES_PASSWORD=%s\n' "$P" > $S/postgres.env
  printf 'KC_DB_PASSWORD=%s\nKC_BOOTSTRAP_ADMIN_PASSWORD=%s\n' "$P" "$B" > $S/keycloak.env
  echo "  did  generated DB + bootstrap-admin passwords"
fi
[ -e $S/aws-acme.env ] || : > $S/aws-acme.env
chmod 600 $S/*
EOF
AK=$(awk '/^## AWS ACME DNS-01/{f=1;next} /^## /{f=0} f&&/Access key ID:/{sub(/.*Access key ID:/,"");gsub(/[`* ]/,"");print;exit}' "$REPO/PASSWORDS.md" 2>/dev/null || true)
SK=$(awk '/^## AWS ACME DNS-01/{f=1;next} /^## /{f=0} f&&/Secret access key:/{sub(/.*Secret access key:/,"");gsub(/[`* ]/,"");print;exit}' "$REPO/PASSWORDS.md" 2>/dev/null || true)
if [[ "$AK" =~ ^AKIA[A-Z0-9]{16}$ && ${#SK} -ge 40 ]]; then
  WANT=$(printf 'AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\n' "$AK" "$SK" | sha256sum | cut -c1-64)
  HAVE=$(vm "sudo sha256sum $DEST/secrets/aws-acme.env | cut -c1-64")
  if [ "$WANT" != "$HAVE" ]; then
    printf 'AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\n' "$AK" "$SK" | vm "sudo install -m 600 /dev/stdin $DEST/secrets/aws-acme.env"
    did "AWS key for acme-dns-lab installed (${AK:0:8}…)"
  else ok "AWS key unchanged (${AK:0:8}…)"; fi
else
  warn "no AWS ACME key in PASSWORDS.md yet — Traefik will serve its default self-signed cert until it is added"
fi
unset AK SK

say "VALIDATE"
vm "cd $DEST && sudo docker compose config --quiet" || die "docker compose config"
ok "compose file valid"
[ "$CHECK_ONLY" -eq 1 ] && { printf '\n  --check: live stack untouched.\n\n'; exit 0; }

say "UP"
vm "cd $DEST && sudo docker compose pull -q && sudo docker compose up -d --remove-orphans" 2>&1 | sed 's/^/  /'
for i in $(seq 1 60); do
  vm "curl -fs -o /dev/null localhost:9000/health/ready" && break; sleep 3
  [ "$i" -eq 60 ] && die "Keycloak not ready after 180 s (sudo docker logs keycloak)"
done
ok "Keycloak ready"

say "MASTER ADMIN"
# kcadm runs inside the container; credentials are passed as arguments on this single-admin VM.
vm "sudo bash -s" <<EOF
set -e
kc() { docker exec keycloak /opt/keycloak/bin/kcadm.sh "\$@" --config /tmp/kcadm.config; }
login() { kc config credentials --server http://localhost:8080 --realm master --user "\$1" --password "\$2" >/dev/null 2>&1; }
if login '$ADMIN_USER' '$ADMIN_PASS'; then
  echo "  ok   permanent admin '$ADMIN_USER' logs in"
else
  B=\$(sed -n 's/^KC_BOOTSTRAP_ADMIN_PASSWORD=//p' $DEST/secrets/keycloak.env)
  login bootstrap "\$B" || { echo "  FAIL neither admin nor bootstrap can log in"; exit 1; }
  kc create users -r master -s username='$ADMIN_USER' -s enabled=true -s email=andrew.gamache@gmail.com -s emailVerified=true >/dev/null
  kc set-password -r master --username '$ADMIN_USER' --new-password '$ADMIN_PASS'
  kc add-roles -r master --uusername '$ADMIN_USER' --rolename admin
  login '$ADMIN_USER' '$ADMIN_PASS'
  ID=\$(kc get users -r master -q username=bootstrap -q exact=true --fields id --format csv --noquotes)
  [ -n "\$ID" ] && kc delete users/\$ID -r master
  echo "  did  created permanent admin '$ADMIN_USER', deleted temporary 'bootstrap'"
fi
EOF

say "VERIFY"
vm "cd $DEST && sudo docker compose ps --format '{{.Name}} {{.Status}}'" | sed 's/^/  /'
printf '  served cert: %s\n' "$(echo | openssl s_client -connect 192.168.1.189:443 -servername $HOST 2>/dev/null | openssl x509 -noout -issuer -enddate 2>/dev/null | tr '\n' ' ')"
printf '  OIDC discovery (master): %s\n' "$(curl -sk -o /dev/null -w %{http_code} --resolve $HOST:443:192.168.1.189 https://$HOST/realms/master/.well-known/openid-configuration)"
printf '\n'
