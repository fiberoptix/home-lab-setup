#!/bin/bash
# zpool-textfile.sh — write ZFS pool capacity/health for node_exporter's textfile collector.
# PVE host only. Phase 22. Run by zpool-textfile.timer every minute.
#
# CAP is `zpool list` CAP — blocks actually allocated — the same number zfs-capacity-alert.sh
# emails on and the startup checklist reads. NEVER the PVE GUI or `zfs list` USED (thin pools).
set -euo pipefail
OUT=/var/lib/node_exporter/textfile/zpool.prom
TMP=$(mktemp "${OUT}.XXXX")
trap 'rm -f "$TMP"' EXIT
{
  echo "# HELP zfs_pool_capacity_percent zpool list CAP (allocated / size), percent."
  echo "# TYPE zfs_pool_capacity_percent gauge"
  echo "# HELP zfs_pool_size_bytes zpool list SIZE."
  echo "# TYPE zfs_pool_size_bytes gauge"
  echo "# HELP zfs_pool_allocated_bytes zpool list ALLOC."
  echo "# TYPE zfs_pool_allocated_bytes gauge"
  echo "# HELP zfs_pool_fragmentation_percent zpool list FRAG."
  echo "# TYPE zfs_pool_fragmentation_percent gauge"
  echo "# HELP zfs_pool_online 1 if the pool health is ONLINE, else 0 (health label carries the state)."
  echo "# TYPE zfs_pool_online gauge"
  zpool list -Hp -o name,size,alloc,cap,frag,health | while IFS=$'\t' read -r n size alloc cap frag health; do
    frag=${frag//-/0}
    echo "zfs_pool_capacity_percent{pool=\"$n\"} $cap"
    echo "zfs_pool_size_bytes{pool=\"$n\"} $size"
    echo "zfs_pool_allocated_bytes{pool=\"$n\"} $alloc"
    echo "zfs_pool_fragmentation_percent{pool=\"$n\"} $frag"
    echo "zfs_pool_online{pool=\"$n\",health=\"$health\"} $([ "$health" = ONLINE ] && echo 1 || echo 0)"
  done
  echo "# HELP zfs_pool_textfile_last_run_timestamp_seconds When this file was written."
  echo "# TYPE zfs_pool_textfile_last_run_timestamp_seconds gauge"
  echo "zfs_pool_textfile_last_run_timestamp_seconds $(date +%s)"
} > "$TMP"
chmod 0644 "$TMP"
mv "$TMP" "$OUT"
trap - EXIT
