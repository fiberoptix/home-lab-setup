#!/usr/bin/env bash
#
# 2-deploy-stack.sh — push stack/ to vm-monitoring-1:/opt/monitoring, validate, bring it up.
# Runs on .195. Phase 22. Idempotent: a re-run with no repo change reports 0 changed files
# and docker compose recreates nothing.
#
# Secrets are NEVER in git. They live only in /opt/monitoring/secrets on the VM (0600):
#   pve.env, grafana_admin_password, alertmanager/{smtp_password,telegram_bot_token,telegram_chat_id}
# This script creates PLACEHOLDERS for the alertmanager ones if absent (alerting is not enabled).
#
# USAGE
#   bash 2-deploy-stack.sh --check   # sync to a staging dir and validate only; live stack untouched
#   bash 2-deploy-stack.sh           # sync, validate, pull, up -d, verify
#
set -euo pipefail

VM="agamache@192.168.1.188"
DEST=/opt/monitoring
HERE="$(cd "$(dirname "$0")" && pwd)"
PROM_IMG=prom/prometheus:v3.17.0
AM_IMG=prom/alertmanager:v0.35.1
BB_IMG=prom/blackbox-exporter:v0.30.0

CHECK_ONLY=0
[ "${1:-}" = "--check" ] && CHECK_ONLY=1

say()  { printf '\n\033[1m━━━ %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32mok\033[0m   %s\n' "$*"; }
did()  { printf '  \033[33mdid\033[0m  %s\n' "$*"; }
die()  { printf '  \033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }
vm()   { ssh -o BatchMode=yes "$VM" "$@"; }

TARGET=$DEST
[ "$CHECK_ONLY" -eq 1 ] && TARGET=$DEST/.staging

say "SYNC stack/ -> $TARGET"
vm "sudo install -d -m 0755 $TARGET"
CHANGED=$(rsync -rlpt --delete --checksum --itemize-changes --rsync-path="sudo rsync" \
    --exclude secrets/ --exclude .staging/ "$HERE/stack/" "$VM:$TARGET/" | grep -c '^[<>c]' || true)
[ "$CHANGED" -eq 0 ] && ok "0 files changed" || did "$CHANGED file(s) changed"

say "SECRETS (presence + ownership only — values never printed)"
vm "sudo sh -c '
  set -e
  install -d -m 0700 $DEST/secrets $DEST/secrets/alertmanager
  for f in pve.env grafana_admin_password opensearch.env opensearch-dashboards.env opensearch_fluentbit_password opensearch_grafana_password; do
    [ -s $DEST/secrets/\$f ] || { echo \"MISSING $DEST/secrets/\$f\"; exit 1; }; done
  chown 472:0 $DEST/secrets/opensearch_grafana_password     # read by grafana (\$__file in the datasource)
  for f in smtp_password telegram_bot_token; do [ -e $DEST/secrets/alertmanager/\$f ] || printf PLACEHOLDER-not-enabled > $DEST/secrets/alertmanager/\$f; done
  [ -e $DEST/secrets/alertmanager/telegram_chat_id ] || printf 0 > $DEST/secrets/alertmanager/telegram_chat_id
  chmod 600 $DEST/secrets/*.env $DEST/secrets/*_password $DEST/secrets/alertmanager/*
  chown 472:0 $DEST/secrets/grafana_admin_password          # grafana runs as uid 472
  f=$DEST/secrets/grafana_oauth_client_secret               # written by sso/3-configure-realm.sh; empty = SSO button fails, local login fine
  [ -e \$f ] || : > \$f; chown 472:0 \$f; chmod 600 \$f
  f=$DEST/secrets/osd_oidc.env                              # also from 3-configure-realm.sh; run it BEFORE this deploy
  [ -s \$f ] || { echo \"MISSING \$f — run sso/3-configure-realm.sh first\"; exit 1; }; chmod 600 \$f
  chown 65534:65534 $DEST/secrets/alertmanager $DEST/secrets/alertmanager/*   # alertmanager runs as nobody
  chmod 700 $DEST/secrets/alertmanager
  [ -L $TARGET/secrets ] || [ -e $TARGET/secrets ] || ln -s $DEST/secrets $TARGET/secrets
'" || die "secrets check"
ok "secrets present; alertmanager placeholders in place"

say "VALIDATE"
vm "docker run --rm --name p22-validate-promtool --entrypoint promtool -v $TARGET/prometheus:/etc/prometheus:ro $PROM_IMG check config /etc/prometheus/prometheus.yml" \
    | sed 's/^/  /' || die "promtool check config"
ls "$HERE/stack/prometheus/tests/"*.yml >/dev/null 2>&1 && \
  { vm "docker run --rm --name p22-validate-ruletest --entrypoint sh -v $TARGET/prometheus:/etc/prometheus:ro -w /etc/prometheus $PROM_IMG -c 'promtool test rules tests/*.yml'" \
    | sed 's/^/  /' || die "promtool test rules"; }
vm "docker run --rm --name p22-validate-amtool --entrypoint amtool -v $TARGET/alertmanager:/etc/alertmanager:ro -v $DEST/secrets/alertmanager:/etc/alertmanager-secrets:ro $AM_IMG check-config /etc/alertmanager/alertmanager.yml" \
    | sed 's/^/  /' || die "amtool check-config"
vm "docker run --rm --name p22-validate-blackbox -v $TARGET/blackbox:/etc/blackbox:ro $BB_IMG --config.file=/etc/blackbox/blackbox.yml --config.check" 2>&1 \
    | sed 's/^/  /'; [ "${PIPESTATUS[0]}" -eq 0 ] || die "blackbox --config.check"
# sudo: compose reads env_file secrets/pve.env (root 0600) on the client side
vm "cd $TARGET && sudo docker compose config --quiet" || die "docker compose config"
ok "compose file valid"

if [ "$CHECK_ONLY" -eq 1 ]; then
    vm "sudo rm -rf $DEST/.staging"
    printf '\n  --check: validated in a staging dir; live stack untouched.\n\n'; exit 0
fi

say "UP"
vm "cd $DEST && sudo docker compose pull -q && sudo docker compose up -d --remove-orphans" 2>&1 | sed 's/^/  /'
# file_sd and rules are re-read on reload; compose only recreates a container whose definition changed
vm "curl -fsS -X POST http://localhost:9091/-/reload && curl -fsS -X POST http://localhost:9093/-/reload && sudo docker kill -s HUP blackbox >/dev/null" \
  && did "prometheus + alertmanager + blackbox reloaded"

say "VERIFY"
sleep 5
vm "cd $DEST && sudo docker compose ps --format '{{.Name}} {{.Status}}'" | sed 's/^/  /'
vm 'for u in http://localhost:9091/-/ready http://localhost:9093/-/ready http://localhost:3000/api/health; do printf "  %-38s %s\n" "$u" "$(curl -s -o /dev/null -w %{http_code} $u)"; done'
printf '\n'
