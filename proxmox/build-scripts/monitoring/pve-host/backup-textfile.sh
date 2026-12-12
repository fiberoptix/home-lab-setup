#!/bin/bash
# backup-textfile.sh — newest vzdump archive per VM in every enabled backup job → node_exporter textfile (Phase 23).
# Runs on the PVE host every 30 min (backup-textfile.timer). Alert BackupStale (rules/37-backups-notices.yml) fires when a
# VM's newest backup is older than 36 h — vzdump renames the archive into place only when the backup succeeded, so the
# newest archive = the last SUCCESSFUL backup. Never-backed-up VMs in a job report 0 (= stale).
set -euo pipefail
OUT=/var/lib/node_exporter/textfile/vzdump.prom
TMP=$(mktemp)
{
  echo "# HELP lab_backup_last_success_timestamp_seconds Newest vzdump archive per VM in an enabled backup job."
  echo "# TYPE lab_backup_last_success_timestamp_seconds gauge"
  awk '/^vzdump:/{j=$2} /^[ \t]+storage/{st[j]=$2} /^[ \t]+vmid/{vm[j]=$2} /^[ \t]+enabled/{en[j]=$2}
       END{for (k in vm) print k, st[k], vm[k], (k in en ? en[k] : 1)}' /etc/pve/jobs.cfg |
  while read -r job storage vmids enabled; do
    [ "$enabled" = 0 ] && continue
    list=$(pvesm list "$storage" --content backup 2>/dev/null || true)
    for id in ${vmids//,/ }; do
      name=$(qm config "$id" 2>/dev/null | sed -n 's/^name: //p')
      last=$(printf '%s\n' "$list" | grep -oE "vzdump-qemu-$id-[0-9]{4}_[0-9]{2}_[0-9]{2}-[0-9]{2}_[0-9]{2}_[0-9]{2}" | sort | tail -1 \
             | sed -E 's/.*-([0-9]{4})_([0-9]{2})_([0-9]{2})-([0-9]{2})_([0-9]{2})_([0-9]{2})$/\1-\2-\3 \4:\5:\6/')
      ts=0; [ -n "$last" ] && ts=$(date -d "$last" +%s)
      echo "lab_backup_last_success_timestamp_seconds{vmid=\"$id\",name=\"$name\",job=\"$job\",storage=\"$storage\"} $ts"
    done
  done
  echo "# HELP lab_backup_textfile_last_run_timestamp_seconds When backup-textfile.sh last ran."
  echo "# TYPE lab_backup_textfile_last_run_timestamp_seconds gauge"
  echo "lab_backup_textfile_last_run_timestamp_seconds $(date +%s)"
} > "$TMP"
chmod 644 "$TMP"
mv "$TMP" "$OUT"
