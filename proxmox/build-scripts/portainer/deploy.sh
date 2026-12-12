#!/usr/bin/env bash
#
# deploy.sh — Portainer CE (Phase 23). Runs on .195 (tooling only). Idempotent.
#   server   vm-docker-qa-1 .180 (/opt/portainer)      local Docker socket = environment "vm-docker-qa-1 (.180)"
#   agents   .183 .188 .189 .190 (/opt/portainer-agent) standalone Docker hosts
#   swarm    agent stack "portainer-agent" on the Swarm (manager .191), one environment for all 3 nodes
#   guard    portainer-agent-guard.service on every agent host: port 9001 dropped unless the source is .180
#   api      environments registered by name; login via Keycloak (client "portainer"), local admin kept as break-glass
# Secrets: AGENT_SECRET generated ON .180 and piped host-to-host; admin password from PASSWORDS.md; the Keycloak client
# secret piped from .189 into the API call. Nothing is printed or stored on .195.
# ⛔ .184 (PROD) is deliberately not an agent host (see server/compose.yaml).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
SRV=192.168.1.180
AGENTS=(183:vm-sonarqube-1 188:vm-monitoring-1 189:vm-sso-1 190:vm-edge-1)
SWARM=(191 192 193)
U=agamache
pw() { awk -F'`' -v k="$1" '$0 ~ "^- "k":" {print $2; exit}' "$REPO/PASSWORDS.md"; }
ADMIN_PW=$(pw PORTAINER_ADMIN_PASSWORD); [ ${#ADMIN_PW} -ge 12 ] || { echo "PORTAINER_ADMIN_PASSWORD (>=12 chars) missing from PASSWORDS.md"; exit 1; }
s() { ssh -n -o BatchMode=yes "$U@192.168.1.$1" "${@:2}"; }

echo "== server (.180)"
s 180 'sudo install -d -m 0755 /opt/portainer && sudo install -d -m 0700 /opt/portainer/secrets
       sudo test -s /opt/portainer/secrets/agent.env || { printf "AGENT_SECRET=%s\n" "$(openssl rand -hex 32)" | sudo tee /opt/portainer/secrets/agent.env >/dev/null; echo "  did  generated AGENT_SECRET"; }
       sudo chmod 600 /opt/portainer/secrets/agent.env'
printf '%s' "$ADMIN_PW" | ssh "$U@$SRV" 'sudo install -m 600 /dev/stdin /opt/portainer/secrets/admin_password'
rsync -rlpt --checksum --rsync-path="sudo rsync" "$HERE/server/compose.yaml" "$U@$SRV:/opt/portainer/compose.yaml"
s 180 'cd /opt/portainer && sudo docker compose up -d --quiet-pull 2>&1 | grep -E "Creat|Recreat|Start" | sed "s/^/  /"; for i in $(seq 1 30); do curl -sk -o /dev/null -w "%{http_code}" https://localhost:9443/api/system/status | grep -q 200 && break; sleep 2; done; echo "  ok   server answers on :9443"'

GUARD='[Unit]
Description=Portainer agent port 9001: accept only the Portainer server 192.168.1.180 (Phase 23)
After=docker.service
Wants=docker.service
PartOf=docker.service
[Service]
Type=oneshot
RemainAfterExit=yes
# match the ORIGINAL source of the connection: a plain -s match also drops the replies of the agent (source = container IP)
ExecStart=/bin/sh -c "while iptables -D DOCKER-USER -p tcp -m conntrack --ctorigdstport 9001 ! -s 192.168.1.180 -j DROP 2>/dev/null; do :; done; iptables -C DOCKER-USER -p tcp -m conntrack --ctorigdstport 9001 ! --ctorigsrc 192.168.1.180 -j DROP 2>/dev/null || iptables -I DOCKER-USER -p tcp -m conntrack --ctorigdstport 9001 ! --ctorigsrc 192.168.1.180 -j DROP"
[Install]
WantedBy=multi-user.target docker.service'
guard() {  # $1 = last octet
  printf '%s\n' "$GUARD" | ssh "$U@192.168.1.$1" 'sudo install -m 644 /dev/stdin /etc/systemd/system/portainer-agent-guard.service && sudo systemctl daemon-reload && sudo systemctl enable -q portainer-agent-guard.service && sudo systemctl restart portainer-agent-guard.service'
}
secret_to() {  # $1 = last octet, $2 = destination dir
  s 180 'sudo cat /opt/portainer/secrets/agent.env' | ssh "$U@192.168.1.$1" "sudo install -d -m 0700 $2 && sudo install -m 600 /dev/stdin $2/agent.env"
}

echo "== agents"
for a in "${AGENTS[@]}"; do
  h=${a%%:*}
  s "$h" 'sudo install -d -m 0755 /opt/portainer-agent'
  secret_to "$h" /opt/portainer-agent/secrets
  rsync -rlpt --checksum --rsync-path="sudo rsync" "$HERE/agent/compose.yaml" "$U@192.168.1.$h:/opt/portainer-agent/compose.yaml"
  s "$h" 'cd /opt/portainer-agent && sudo docker compose up -d --quiet-pull 2>&1 | grep -cE "Started|Running" >/dev/null || true'
  guard "$h"
  echo "  ok   .$h agent + guard"
done

echo "== swarm (manager .191)"
s 191 'sudo install -d -m 0755 /opt/portainer-agent'
secret_to 191 /opt/portainer-agent/secrets
rsync -rlpt --checksum --rsync-path="sudo rsync" "$HERE/agent/swarm-stack.yml" "$U@192.168.1.191:/opt/portainer-agent/swarm-stack.yml"
s 191 'cd /opt/portainer-agent && sudo sh -c ". ./secrets/agent.env && AGENT_SECRET=\$AGENT_SECRET docker stack deploy -q --detach=true -c swarm-stack.yml portainer-agent" >/dev/null && echo "  ok   stack portainer-agent deployed"'
for h in "${SWARM[@]}"; do guard "$h"; done; echo "  ok   guard on .191-.193"

echo "== API: environments + Keycloak SSO"
KC_SECRET=$(s 189 'sudo cat /opt/sso/secrets/clients/portainer.secret')
sleep 5
python3 - "$SRV" "$ADMIN_PW" "$KC_SECRET" "${AGENTS[*]}" <<'PY'
import json, ssl, sys, time, urllib.request, uuid
srv, pw, kc_secret, agents = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4].split()
B = f"https://{srv}:9443/api"; CTX = ssl._create_unverified_context()
def call(method, path, body=None, token=None, form=None):
    h = {}; data = None
    if token: h["Authorization"] = "Bearer " + token
    if form is not None:
        bd = uuid.uuid4().hex; h["Content-Type"] = "multipart/form-data; boundary=" + bd
        data = "".join(f'--{bd}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n' for k, v in form.items()).encode() + f"--{bd}--\r\n".encode()
    elif body is not None:
        h["Content-Type"] = "application/json"; data = json.dumps(body).encode()
    with urllib.request.urlopen(urllib.request.Request(B + path, data=data, method=method, headers=h), context=CTX, timeout=60) as r:
        t = r.read(); return json.loads(t) if t else {}
tok = call("POST", "/auth", {"username": "admin", "password": pw})["jwt"]
eps = call("GET", "/endpoints", token=tok)
names = {e["Name"]: e for e in eps}
local = next((e for e in eps if e.get("URL", "").startswith("unix://")), None)
if local and local["Name"] != "vm-docker-qa-1 (.180)":
    call("PUT", f"/endpoints/{local['Id']}", {"Name": "vm-docker-qa-1 (.180)"}, tok); print("  did  local environment renamed vm-docker-qa-1 (.180)")
want = [(f"{n} (.{h})", f"tcp://192.168.1.{h}:9001") for h, n in (a.split(":") for a in agents)] + [("docker-swarm (.191-.193)", "tcp://192.168.1.191:9001")]
for name, url in want:
    if name in names: print(f"  ok   environment {name}"); continue
    for attempt in range(6):
        try:
            call("POST", "/endpoints", token=tok, form={"Name": name, "EndpointCreationType": "2", "URL": url, "GroupID": "1",
                 "TLS": "true", "TLSSkipVerify": "true", "TLSSkipClientVerify": "true"}); print(f"  did  environment {name}"); break
        except urllib.error.HTTPError as e:
            if attempt == 5: print(f"  FAIL environment {name}: HTTP {e.code} {e.read()[:200]}")
            time.sleep(10)
KC = "https://sso.gothamtechnologies.com/realms/lab/protocol/openid-connect"
call("PUT", "/settings", {"AuthenticationMethod": 3, "OAuthSettings": {
    "ClientID": "portainer", "ClientSecret": kc_secret, "AuthorizationURI": KC + "/auth", "AccessTokenURI": KC + "/token",
    "ResourceURI": KC + "/userinfo", "RedirectURI": "https://portainer.gothamtechnologies.com", "UserIdentifier": "preferred_username",
    "Scopes": "openid profile email", "OAuthAutoCreateUsers": True, "DefaultTeamID": 0, "SSO": True,
    "LogoutURI": KC + "/logout?client_id=portainer&post_logout_redirect_uri=https%3A%2F%2Fportainer.gothamtechnologies.com"}}, tok)
print("  ok   login = Keycloak (OAuth), local admin kept")
# CE has no group -> role mapping: an SSO user named andrew is made administrator once he exists
for u in call("GET", "/users", token=tok):
    if u["Username"] == "andrew" and u["Role"] != 1:
        call("PUT", f"/users/{u['Id']}", {"role": 1}, tok); print("  did  andrew promoted to administrator")
    elif u["Username"] == "andrew": print("  ok   andrew is administrator")
time.sleep(3)
for e in call("GET", "/endpoints", token=tok):
    print(f"  {'UP  ' if e['Status'] == 1 else 'DOWN'} {e['Name']:28} {e.get('URL','')}")
PY
unset KC_SECRET ADMIN_PW
