#!/bin/bash
# opensearch/bootstrap.sh — one-time + idempotent OpenSearch setup for the Phase 22 log tier.
# Runs ON vm-monitoring-1 as root:   sudo bash /opt/monitoring/opensearch/bootstrap.sh
# (3-opensearch-bootstrap.sh on .195 does exactly that.) Passwords come from /opt/monitoring/secrets
# and are never printed.
#
#  1. demo users with well-known passwords (kibanaro, logstash, readall, ...) -> deleted
#  2. kibanaserver (reserved; the API refuses) -> rotated via securityadmin backup/edit/upload
#  3. roles logs_writer (Fluent Bit) / logs_reader (Grafana) + users fluentbit / grafana
#  4. index template logs-*  (1 shard, 0 replicas — single node; strings as keyword)
#  5. ISM policy logs-90d    (delete at 90 days; auto-attached to new logs-* indices)
set -euo pipefail
S=/opt/monitoring/secrets
D=/opt/monitoring/opensearch
# opensearch.env keeps the STRONG initial password on purpose: the image's first-start demo installer rejects
# weak ones, so a recreated container with a weak value would not start. The live admin password (changed
# Dec 11 by Andrew's choice) is in opensearch_admin_password.
if [ -s $S/opensearch_admin_password ]; then ADMIN_PW=$(cat $S/opensearch_admin_password)
else ADMIN_PW=$(sed -n 's/^OPENSEARCH_INITIAL_ADMIN_PASSWORD=//p' $S/opensearch.env); fi
KS_PW=$(sed -n 's/^OPENSEARCH_PASSWORD=//p' $S/opensearch-dashboards.env)
FB_PW=$(cat $S/opensearch_fluentbit_password)
GR_PW=$(cat $S/opensearch_grafana_password)
OS=https://localhost:9200
ok()  { printf '  ok   %s\n' "$*"; }
did() { printf '  did  %s\n' "$*"; }
api() { # method path [json]
    curl -sk -u "admin:$ADMIN_PW" -X "$1" "$OS$2" -H 'Content-Type: application/json' ${3:+-d "$3"}; }
code() { curl -sk -o /dev/null -w '%{http_code}' -u "$1" "$OS/"; }

[ "$(code "admin:$ADMIN_PW")" = 200 ] || { echo "admin auth failed"; exit 1; }
ok "admin authenticates"

echo "== 1. demo users"
for u in anomalyadmin kibanaro logstash readall snapshotrestore; do
    if api GET "/_plugins/_security/api/internalusers/$u" | grep -q "\"$u\""; then
        api DELETE "/_plugins/_security/api/internalusers/$u" >/dev/null; did "deleted demo user $u"
    else ok "no demo user $u"; fi
done

echo "== 2. kibanaserver password"
if [ "$(code "kibanaserver:$KS_PW")" = 200 ]; then ok "kibanaserver already on the rotated password"
else
    docker exec -e KS="$KS_PW" opensearch bash -c '
      set -e; cd /usr/share/opensearch
      T=plugins/opensearch-security/tools
      H=$($T/hash.sh -p "$KS" 2>/dev/null | tail -1)
      rm -rf /tmp/secbak && mkdir /tmp/secbak
      A="-icl -nhnv -cacert config/root-ca.pem -cert config/kirk.pem -key config/kirk-key.pem"
      $T/securityadmin.sh -backup /tmp/secbak $A >/dev/null
      sed -i "/^kibanaserver:/,/hash:/ s|hash: .*|hash: \"$H\"|" /tmp/secbak/internal_users.yml
      $T/securityadmin.sh -f /tmp/secbak/internal_users.yml -t internalusers $A >/dev/null
      rm -rf /tmp/secbak'
    [ "$(code "kibanaserver:$KS_PW")" = 200 ] && did "kibanaserver rotated" || { echo "kibanaserver rotation failed"; exit 1; }
fi
[ "$(code "kibanaserver:kibanaserver")" = 401 ] && ok "demo kibanaserver/kibanaserver now REJECTED (401)" || { echo "demo password still works!"; exit 1; }

echo "== 3. roles + users"
api PUT /_plugins/_security/api/roles/logs_writer "$(cat $D/role-logs_writer.json)" | grep -qE '"status":"(OK|CREATED)"' && ok "role logs_writer"
api PUT /_plugins/_security/api/roles/logs_reader "$(cat $D/role-logs_reader.json)" | grep -qE '"status":"(OK|CREATED)"' && ok "role logs_reader"
for pair in "fluentbit:$FB_PW:logs_writer" "grafana:$GR_PW:logs_reader"; do
    u=${pair%%:*}; rest=${pair#*:}; pw=${rest%:*}; role=${rest##*:}
    if [ "$(code "$u:$pw")" = 200 ]; then ok "user $u (password current)"
    else
        body=$(python3 -c 'import json,sys; print(json.dumps({"password": sys.argv[1], "description": "Phase 22 " + sys.argv[2]}))' "$pw" "$role")
        api PUT "/_plugins/_security/api/internalusers/$u" "$body" | grep -qE '"status":"(OK|CREATED)"' && did "user $u set"
    fi
    api PUT "/_plugins/_security/api/rolesmapping/$role" "{\"users\":[\"$u\"]}" | grep -qE '"status":"(OK|CREATED)"' && ok "mapping $role -> $u"
done

echo "== 4. index template logs-*"
api PUT /_index_template/logs "$(cat $D/index-template-logs.json)" | grep -q '"acknowledged":true' && ok "index template logs"

echo "== 5. ISM policy logs-90d (Andrew Dec 11 2026: 90 days of logs; replaced logs-30d)"
CUR=$(api GET /_plugins/_ism/policies/logs-90d)
if echo "$CUR" | grep -q '"_seq_no"'; then
    SEQ=$(echo "$CUR" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["_seq_no"], d["_primary_term"])')
    api PUT "/_plugins/_ism/policies/logs-90d?if_seq_no=${SEQ% *}&if_primary_term=${SEQ#* }" "$(cat $D/ism-logs-90d.json)" | grep -q '"_id":"logs-90d"' && ok "ISM policy logs-90d (updated)"
else
    api PUT /_plugins/_ism/policies/logs-90d "$(cat $D/ism-logs-90d.json)" | grep -q '"_id":"logs-90d"' && did "ISM policy logs-90d created"
fi
# every logs-* index must be on logs-90d (covers indices created under the old logs-30d policy, deleted Dec 11)
for idx in $(api GET "/_plugins/_ism/explain/logs-*" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(" ".join(k for k,v in d.items() if k.startswith("logs-") and isinstance(v,dict) and v.get("policy_id")!="logs-90d"))'); do
    api POST "/_plugins/_ism/change_policy/$idx" '{"policy_id":"logs-90d"}' | grep -q '"updated_indices":1' && did "$idx moved to logs-90d" || echo "  FAIL could not move $idx"
done
api GET /_plugins/_ism/policies/logs-30d | grep -q '"_seq_no"' && api DELETE /_plugins/_ism/policies/logs-30d >/dev/null && did "old policy logs-30d deleted"
echo "== done"
