#!/bin/bash
# measure.sh — Phase 22 capacity numbers, the D5-style check (phase20). Runs ON vm-monitoring-1:
#   sudo bash /opt/monitoring/measure.sh            # print
#   (a one-shot timer runs it at +24 h and appends to /opt/monitoring/measurements.log)
set -euo pipefail
P=http://localhost:9091
q() { curl -s "$P/api/v1/query" --data-urlencode "query=$1" | python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(r[0]["value"][1] if r else "n/a")'; }
A=$(cat /opt/monitoring/secrets/opensearch_admin_password 2>/dev/null || sed -n 's/^OPENSEARCH_INITIAL_ADMIN_PASSWORD=//p' /opt/monitoring/secrets/opensearch.env)
echo "=== $(date '+%F %T %Z') ==="
echo "prometheus uptime h      : $(q '(time() - process_start_time_seconds{job="prometheus"}) / 3600' | cut -c1-6)"
echo "active series (head)     : $(q 'prometheus_tsdb_head_series')"
echo "samples/s ingested       : $(q 'rate(prometheus_tsdb_head_samples_appended_total[10m])' | cut -c1-8)"
echo "TSDB blocks bytes        : $(q 'prometheus_tsdb_storage_blocks_bytes')"
echo "WAL dir bytes            : $(du -sb /var/lib/docker/volumes/monitoring_prometheus_data/_data/wal 2>/dev/null | cut -f1)"
echo "prometheus volume        : $(du -sh /var/lib/docker/volumes/monitoring_prometheus_data/_data | cut -f1)"
echo "prometheus RSS bytes     : $(q 'process_resident_memory_bytes{job="prometheus"}')"
echo "opensearch logs-* store  : $(curl -sk -u "admin:$A" 'https://localhost:9200/_cat/indices/logs-*?h=store.size&bytes=b' | awk '{s+=$1} END{print s+0}') bytes, docs $(curl -sk -u "admin:$A" 'https://localhost:9200/_cat/indices/logs-*?h=docs.count' | awk '{s+=$1} END{print s+0}')"
echo "opensearch volume        : $(du -sh /var/lib/docker/volumes/monitoring_opensearch_data/_data | cut -f1)"
echo "VM root fs               : $(df -h / | awk 'NR==2{print $3" used of "$2" ("$5")"}')"
echo "VM MemAvailable          : $(awk '/MemAvailable/{printf "%.1f GiB", $2/1048576}' /proc/meminfo) of $(awk '/MemTotal/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)"
echo "containers (mem)         :"; docker stats --no-stream --format '  {{.Name}} {{.MemUsage}} cpu {{.CPUPerc}}'
