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

# handoff <clientId> <ssh target> <destination file on that host> <owner uid the app reads it as> [ENV_KEY]
# With ENV_KEY the file is written as an env file (ENV_KEY=<secret>) for compose env_file.
handoff() {
  local fmt="cat" want have
  [ -n "${5:-}" ] && fmt="sed s/^/$5=/"
  want=$(ssh -n "$SSO" "sudo $fmt /opt/sso/secrets/clients/$1.secret | sha256sum | cut -c1-64")
  have=$(ssh -n "$2" "sudo sha256sum $3 2>/dev/null | cut -c1-64" || true)
  if [ "$want" = "$have" ]; then
    ssh -n "$2" "sudo chown $4:0 $3"; printf '  ok   %s secret already on %s\n' "$1" "$2"; return
  fi
  ssh -n "$SSO" "sudo $fmt /opt/sso/secrets/clients/$1.secret" | ssh "$2" "sudo install -m 600 -o $4 -g 0 /dev/stdin $3"
  printf '  did  %s secret -> %s:%s\n' "$1" "$2" "$3"
}
handoff grafana agamache@192.168.1.188 /opt/monitoring/secrets/grafana_oauth_client_secret 472   # grafana container uid
handoff opensearch-dashboards agamache@192.168.1.188 /opt/monitoring/secrets/osd_oidc.env 0 OSD_OIDC_CLIENT_SECRET

# Proxmox VE: OpenID realm "keycloak" (users andrew@keycloak; groups <name>-keycloak synced from the groups claim
# on every login). root@pam is untouched = break-glass. The client key reaches pveum through a pipe.
# /etc/hosts on .150 carries sso.gothamtechnologies.com (router DNS drops private answers, F16).
ssh -n "$SSO" "sudo cat /opt/sso/secrets/clients/proxmox.secret" | ssh root@192.168.1.150 'set -e
  K=$(cat)
  set -- --issuer-url https://sso.gothamtechnologies.com/realms/lab --client-id proxmox --client-key "$K" \
    --groups-claim groups --groups-autocreate 1 --groups-overwrite 1 --autocreate 1 --scopes "openid email profile" \
    --comment "Gotham Lab SSO (Keycloak realm lab, Phase 23 C)"
  if pveum realm list --output-format json | grep -q "\"realm\":\"keycloak\""; then
    pveum realm modify keycloak "$@"; echo "  ok   PVE realm keycloak (settings re-applied)"
  else
    pveum realm add keycloak --type openid --username-claim username "$@"; echo "  did  PVE realm keycloak"
  fi
  for g in lab-admins lab-viewers; do
    pveum group list --output-format json | grep -q "\"groupid\":\"$g-keycloak\"" \
      || { pveum group add $g-keycloak --comment "Keycloak group $g (Phase 23 C)"; echo "  did  PVE group $g-keycloak"; }
  done
  pveum acl modify / --groups lab-admins-keycloak --roles Administrator
  pveum acl modify / --groups lab-viewers-keycloak --roles PVEAuditor
  echo "  ok   ACL /: lab-admins-keycloak=Administrator, lab-viewers-keycloak=PVEAuditor"'

# GitLab CE (.181): omniauth block (sso/gitlab/omniauth.rb) between markers in gitlab.rb; reconfigure ONLY when the
# block or the secret changed (puma restarts, ~1 min). CE cannot map groups to admin: andrew is promoted once.
GL=agamache@192.168.1.181
HERE="$(cd "$(dirname "$0")" && pwd)"
SECRET_STATE=$(handoff gitlab "$GL" /etc/gitlab/oidc_client_secret 0); echo "$SECRET_STATE"
BLOCK_STATE=$(ssh "$GL" 'sudo python3 - /etc/gitlab/gitlab.rb' <<PY
import sys, re, shutil, time
p = sys.argv[1]; new = """$(cat "$HERE/gitlab/omniauth.rb")"""
s = open(p).read()
m = re.search(r"### BEGIN Phase 23 C SSO.*?### END Phase 23 C SSO\n?", s, re.S)
cur = m.group(0) if m else None
if cur is not None and cur.strip() == new.strip():
    print("SAME")
else:
    shutil.copy2(p, p + ".bak-p23-" + time.strftime("%Y%m%d-%H%M%S"))
    s = s.replace(cur, new) if cur else s.rstrip("\n") + "\n\n" + new
    open(p, "w").write(s); print("CHANGED")
PY
)
if [ "$BLOCK_STATE" = SAME ] && [[ "$SECRET_STATE" == *"  ok "* ]]; then
  echo "  ok   GitLab omniauth block unchanged — no reconfigure"
else
  echo "  did  GitLab omniauth block $BLOCK_STATE (gitlab.rb backed up) — reconfiguring"
  ssh -n "$GL" 'sudo gitlab-ctl reconfigure >/tmp/p23-reconfigure.log 2>&1 && echo "  ok   reconfigure" || { echo "  FAIL reconfigure — tail /tmp/p23-reconfigure.log on .181"; exit 1; }
    for i in $(seq 1 60); do [ "$(curl -s -o /dev/null -w %{http_code} http://localhost/users/sign_in)" = 200 ] && break; sleep 5; done
    echo "  ok   GitLab sign-in page $(curl -s -o /dev/null -w %{http_code} http://localhost/users/sign_in)"'
fi
ssh -n "$GL" 'sudo gitlab-rails runner "u = User.joins(:identities).where(identities: {provider: %q(openid_connect), extern_uid: %q(andrew)}).first; if u.nil? then puts %q(  --   andrew has not signed in to GitLab via SSO yet (promote on next run)); elsif u.admin then puts %q(  ok   GitLab user ) + u.username + %q( is admin); else u.update!(admin: true); puts %q(  did  GitLab user ) + u.username + %q( promoted to admin (lab-admins; CE has no group sync)); end" 2>/dev/null'
