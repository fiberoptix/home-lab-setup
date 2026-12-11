#!/bin/bash
#
# setup_cadvisor.sh - Run cAdvisor (per-container metrics) as a Docker container on :8081
#
# Usage (two steps, never curl | bash):
#   wget http://192.168.1.195/ubuntu/setup_cadvisor.sh
#   sudo bash setup_cadvisor.sh            # install / converge
#   sudo bash setup_cadvisor.sh --check    # report only, change nothing
#
# Phase 22 (Dec 11, 2026). Scraped by Prometheus on vm-monitoring-1 (.188).
# Idempotent: the container carries a label with the hash of its own definition; a re-run
# with the same definition reports "0 changes" and does not recreate it.
#
# NOTES:
#   - Port 8081, not cAdvisor's 8080: Traefik (.184) and Jenkins (.185) own 8080.
#   - Docker 29 here mostly uses the containerd image store ("overlayfs" driver). cAdvisor
#     >= 0.55 handles it (google/cadvisor#3709); 0.61.1 is pinned. Data root must be the
#     default /var/lib/docker (#3976) - the script refuses otherwise.
#   - Privileged + /dev/kmsg is cAdvisor's documented run mode (OOM events, disk I/O).
#     With /var/run mounted it can read the Docker socket: treat it as root-equivalent.
#   - restart=always, not unless-stopped (phase22 F1: an unless-stopped Traefik stayed down 67 h).
#   - Heavy metric groups are disabled to keep series per container ~low.

set -euo pipefail

IMAGE=ghcr.io/google/cadvisor:v0.61.1
NAME=cadvisor
PORT=8081

CHECK_ONLY=0
[ "${1:-}" = "--check" ] && CHECK_ONLY=1
[ "$EUID" -eq 0 ] || { echo "ERROR: run with sudo"; exit 1; }
command -v docker >/dev/null || { echo "ERROR: no docker on this host"; exit 1; }

ok()   { printf '  ok   %s\n' "$*"; }
need() { printf '  ->   %s\n' "$*"; CHANGES=$((CHANGES+1)); }
die()  { printf '  FAIL %s\n' "$*" >&2; exit 1; }
CHANGES=0

echo "== cAdvisor ${IMAGE##*:} on $(hostname) =="

ROOT=$(docker info --format '{{.DockerRootDir}}')
[ "$ROOT" = "/var/lib/docker" ] || die "Docker data root is $ROOT, not /var/lib/docker (cadvisor#3976) - refusing"
ok "docker root $ROOT, storage driver $(docker info --format '{{.Driver}}')"

ARGS=(
  --docker_only=true
  --housekeeping_interval=30s
  --max_housekeeping_interval=60s
  --store_container_labels=false
  --whitelisted_container_labels=com.docker.compose.project,com.docker.compose.service,com.docker.swarm.service.name
  --disable_metrics=advtcp,cpu_topology,cpuset,hugetlb,memory_numa,percpu,perf_event,process,referenced_memory,resctrl,sched,tcp,udp
)
RUN=(
  --name "$NAME" --restart always --detach
  --privileged --device /dev/kmsg
  --publish "$PORT:8080"
  --volume /:/rootfs:ro --volume /var/run:/var/run:ro --volume /sys:/sys:ro
  --volume /var/lib/docker/:/var/lib/docker:ro --volume /dev/disk/:/dev/disk:ro
  --log-opt max-size=10m --log-opt max-file=3
)
HASH=$(printf '%s ' "$IMAGE" "${RUN[@]}" "${ARGS[@]}" | sha256sum | cut -c1-16)

CUR_HASH=$(docker inspect -f '{{index .Config.Labels "lab.config-hash"}}' "$NAME" 2>/dev/null || true)
CUR_STATE=$(docker inspect -f '{{.State.Status}}' "$NAME" 2>/dev/null || true)

if [ "$CUR_HASH" = "$HASH" ] && [ "$CUR_STATE" = "running" ]; then
    ok "container $NAME running with current definition ($HASH)"
else
    OWNER=$(ss -tlnpH "sport = :$PORT" 2>/dev/null | head -1 || true)
    [ -z "$OWNER" ] || [ -n "$CUR_STATE" ] || die ":$PORT already in use: $OWNER"
    need "container $NAME: ${CUR_STATE:-absent}${CUR_HASH:+ (hash $CUR_HASH)} -> running ($HASH)"
    if [ "$CHECK_ONLY" -eq 0 ]; then
        docker pull -q "$IMAGE" >/dev/null
        docker rm -f "$NAME" >/dev/null 2>&1 || true
        docker run "${RUN[@]}" --label "lab.config-hash=$HASH" --label "lab.managed-by=setup_cadvisor.sh" \
            "$IMAGE" "${ARGS[@]}" >/dev/null
    fi
fi

if [ "$CHECK_ONLY" -eq 0 ]; then
    for _ in $(seq 1 20); do curl -fs "http://127.0.0.1:$PORT/metrics" -o /dev/null 2>/dev/null && break; sleep 1; done
    N=$(curl -fsS "http://127.0.0.1:$PORT/metrics" | grep -E '^container_cpu_usage_seconds_total\{' | grep -c 'name="' || true)
    [ "$N" -gt 0 ] && ok "serving :$PORT, $N named containers seen" || die "serving no named-container series on :$PORT (containerd store issue?)"
    # crio/podman "no such file" factory lines at start-up are normal; these are the containerd-store failures
    ERRS=$(docker logs --since 2m "$NAME" 2>&1 | grep -ciE 'failed to identify the read-write layer|layerdb/mounts|rootDiskErr' || true)
    [ "$ERRS" -eq 0 ] && ok "no layer/rootfs errors in its log" || printf '  warn %s layer/rootfs errors in the last 2 min of its log\n' "$ERRS"
fi

echo "== $CHANGES change(s)$([ "$CHECK_ONLY" -eq 1 ] && echo ' needed (--check: nothing done)') =="
