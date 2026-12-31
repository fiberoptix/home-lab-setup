#!/bin/bash
# refresh.sh - Update and reboot all home-lab VMs in parallel with live status.
#
# Lives at: /usr/local/bin/refresh.sh on the Proxmox host (192.168.1.150)
# Invoked as: `refresh` (alias in /root/.bashrc)
#
# Behavior:
#   - SSHes into each VM as agamache (key auth, no password)
#   - Records current uptime BEFORE update (used to detect reboot)
#   - Runs apt update + apt upgrade non-interactively
#   - On success, runs `sudo init 6` to reboot
#   - All VMs are refreshed in parallel; per-VM logs in /tmp/refresh-<ip>.log
#   - Redraws a live status screen every 30s until all VMs reach a terminal state
#
# Per-VM status:
#   RUNNING  - SSH session active, apt is working
#   SHUTDOWN - SSH ended (init 6 fired) but VM is still up (mid-shutdown)
#   BOOTING  - SSH ended, host unreachable (reboot in progress)
#   DONE     - Host back online with fresh uptime (reboot complete)
#   FAILED   - SSH ended; host stayed up with unchanged uptime past grace window
#              (apt likely failed before init 6 could fire)
#
# 🚨 DONE MEANS THE HOST REBOOTED, NOT THAT ITS SERVICES CAME BACK (Dec 11, 2026, phase22 F1): the Dec 8
# run reported every VM DONE while Traefik on .184 stayed down for 67 h. So the pre-flight now records each
# VM's RUNNING containers, and after the run a SERVICE CHECK waits up to 5 min for every one of them to be
# running again; any still missing are named, and the script exits 2. Also: `apt-get clean` after the
# upgrade (the masked apt timers no longer autoclean - up to 10 GB of .debs per VM had accumulated).
#
# Dec 31, 2026 - two changes after Traefik on .184 stayed down AGAIN (cause found and fixed the same day:
# its log rotation used `docker kill --signal`, which marks a container "manually stopped"):
#   - The service check now STARTS a container that is still missing after SVC_START_AFTER seconds
#     (`docker start`, once: same image, same config) and says so. Still missing after that = exit 2.
#   - `--with-new-pkgs`: plain `apt-get upgrade` holds back anything that needs a NEW package, which
#     includes every new kernel. The upgrade itself still never removes packages.
#   - Old kernels are removed after the upgrade: the newest and the one running before the reboot stay.
#
# ---------------------------------------------------------------------------
# PATCHING POLICY (Andrew, Aug 20, 2026): THIS SCRIPT IS THE ONLY WAY LAB VMs
# GET UPGRADED. `unattended-upgrades` and the apt-daily timers are MASKED on
# every VM, so nothing patches itself on its own schedule.
#
# Why: before this, boxes .181-.184 had BOTH mechanisms - refresh.sh (deliberate,
# windowed, you are watching) and unattended-upgrades (unscheduled, invisible,
# can restart a service mid-job). Two upgrade paths where one is uncontrolled is
# worse than either alone, because the state you think you froze can move.
#
# Consequence to accept: a VM NOT in the list below now gets NO automatic
# security patching at all. That is deliberate for .186 and .191-.193, whose
# whole point is a frozen known state - patch those by hand, on purpose.
#
# Not covered: snaps refresh themselves on snapd's own timer regardless of the
# apt masking (e.g. .181, measured Sep 28, 2026). The k8s nodes have no snaps.
# ---------------------------------------------------------------------------
#
# VMs targeted (the list below is keyed by IP, not VMID, so re-numbering a VM in
# Proxmox does not affect this script):
#   .180  vm-docker-qa-1 (Proxmox VM ID 180; was ID 200 / vm-kubernetes-1 until Aug 20, 2026)
#   .181  vm-gitlab-1
#   .182  vm-gitrun-1
#   .183  vm-sonarqube-1
#   .184  vm-www-1
#   .185  vm-jenkins-1 (added Aug 20, 2026, Phase 17 - replaced the destroyed vm-openclaw-1)
#   .187  vm-k3s-rancher-1 (added Oct 27, 2026, Phase 20 - single-node K3s + Rancher; OS only,
#         K3s/Rancher are pinned and not apt-managed; one node, so a reboot is safe: ~63 s to Rancher)
#
# Deliberately NOT targeted - frozen known state, patch by hand:
#   .186  vm-k8-redpanda-1 (k3s POC)
#   .191-.193  docker-swarm-1..3
#
# 🚨 NEVER add the Phase 18 kubeadm nodes (.201-.205): this script reboots every
# target AT ONCE, and rebooting the three control planes together loses etcd
# quorum. They are patched one node at a time by the maintenance drill
# (drain -> apt update && apt full-upgrade -> reboot -> Ready -> uncordon), with
# etcd health confirmed between control planes. Masked like every other VM.

set -u

# ---------------------------------------------------------------------------
# tmux self-wrap: make `refresh` survive a disconnected Proxmox web console
# (the node Shell is a websocket session; navigating to a VM's console sends
# SIGHUP and used to kill the run mid-flight). With tmux the run is owned by a
# daemon reparented to PID 1, so it keeps going and is re-attachable.
#
# When invoked on a terminal, not already inside tmux, and tmux is installed:
#   - if a "refresh" session already exists -> ATTACH to it (does NOT re-run)
#   - otherwise                             -> start the run in a new session
# After the run ends, the pane is held so a reconnecting user can read the
# final summary (press Enter to close, Ctrl-b then d to detach at any time).
# Non-interactive callers (no tty, e.g. cron) fall through and run directly;
# per-VM logs in /tmp/refresh-<ip>.log are written either way.
# ---------------------------------------------------------------------------
REFRESH_TMUX_SESSION="refresh"
if [ -z "${TMUX:-}" ] && [ -t 1 ] && command -v tmux >/dev/null 2>&1; then
    if tmux has-session -t "$REFRESH_TMUX_SESSION" 2>/dev/null; then
        exec tmux attach-session -t "$REFRESH_TMUX_SESSION"
    fi
    exec tmux new-session -s "$REFRESH_TMUX_SESSION" \
        "bash '$0'; printf '\n[refresh finished — press Enter to close this window, or Ctrl-b then d to detach]\n'; read -r _"
fi

VMS=(
    "192.168.1.180"
    "192.168.1.181"
    "192.168.1.182"
    "192.168.1.183"
    "192.168.1.184"
    "192.168.1.185"
    "192.168.1.187"
    "192.168.1.188"   # vm-monitoring-1 (Phase 22)
    "192.168.1.189"   # vm-sso-1, Keycloak (Phase 23)
    "192.168.1.190"   # vm-edge-1, lab DNS + site proxy (Phase 23) — servers use 8.8.8.8 alongside while it reboots
)

SSH_USER="agamache"

# Long-running SSH (the actual upgrade session)
SSH_OPTS=(
    -o BatchMode=yes
    -o StrictHostKeyChecking=accept-new
    -o ConnectTimeout=10
    -o ServerAliveInterval=15
    -o ServerAliveCountMax=3
    -o LogLevel=ERROR
)

# Fast probe SSH (used by the status loop)
PROBE_OPTS=(
    -o BatchMode=yes
    -o StrictHostKeyChecking=accept-new
    -o ConnectTimeout=3
    -o LogLevel=ERROR
)

# Old-kernel cleanup (Dec 31, 2026), run on each VM after the upgrade and before the reboot.
# Keeps two: the newest (runs after the reboot) and the one running now (the fallback in the GRUB menu). If the running
# one IS the newest, keeps the next one down. Picks packages by kernel version, NOT `apt autoremove`: that would also
# strip the desktop packages .185 keeps on purpose. If apt would remove anything else, nothing is removed.
# KERNEL_DRY=1 = only say what it would do.
KERNEL_CMD='clean_kernels() {
    local run all newest keep old v pkgs="" sim bad
    run=$(uname -r)
    all=$(dpkg-query -W -f="\${db:Status-Abbrev} \${Package}\n" "linux-image-[0-9]*" 2>/dev/null | sed -n "s/^ii  *linux-image-//p" | sort -V)
    newest=$(echo "$all" | tail -n 1)
    if ! echo "$all" | grep -qxF -- "$run"; then echo "[kernels] running $run is not a packaged kernel: nothing removed"; return 0; fi
    if [ ! -s "/boot/vmlinuz-$newest" ] || [ ! -s "/boot/initrd.img-$newest" ]; then echo "[kernels] $newest is incomplete in /boot: nothing removed"; return 0; fi
    keep=$(printf "%s\n" "$newest" "$run" | sort -u)
    [ "$newest" = "$run" ] && keep=$(echo "$all" | tail -n 2)
    old=$(echo "$all" | grep -vxF -- "$keep" || true)
    if [ -z "$old" ]; then echo "[kernels] keeping: $(echo $keep) - nothing old to remove"; return 0; fi
    for v in $old; do
        v=$(echo "${v%-*}" | sed "s/\./\\\\./g")
        pkgs="$pkgs $(dpkg-query -W -f="\${db:Status-Abbrev} \${Package}\n" "linux-*" 2>/dev/null | sed -n "s/^ii  *//p" | grep -E -- "-$v(-[a-z]+)?$" || true)"
    done
    sim=$(sudo -n apt-get -s purge $pkgs | sed -n "s/^\(Purg\|Remv\|Inst\) \([^ ]*\).*/\2/p" | sort -u)
    bad=$(echo "$sim" | grep -vxF -- "$(printf "%s\n" $pkgs)" || true)
    if [ -z "$sim" ] || [ -n "$bad" ]; then echo "[kernels] apt would also touch: $(echo $bad) - nothing removed"; return 0; fi
    echo "[kernels] keeping: $(echo $keep) | removing: $(echo $old) ($(echo "$sim" | wc -l) packages)"
    [ "${KERNEL_DRY:-0}" = "1" ] && return 0
    sudo -n apt-get -y -qq purge $pkgs
}'

REMOTE_CMD="$KERNEL_CMD"'
set -e
export DEBIAN_FRONTEND=noninteractive
sudo -n apt-get update -y -qq
sudo -n apt-get -y -qq \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold \
    --with-new-pkgs upgrade
clean_kernels
sudo -n apt-get clean
sudo -n init 6'

# Containers running on a VM, one name per line, sorted ("" on a host without docker, e.g. .187).
CTR_CMD='command -v docker >/dev/null 2>&1 && sudo -n docker ps --format "{{.Names}}" | sort || true'
SVC_WAIT_SECS=300
SVC_START_AFTER=60           # still missing after this long -> `docker start` it, once per VM

# Non-destructive self-test hook. Set REFRESH_SELFTEST=1 to exercise the
# parallel-launch, live-status, and tmux detach/reattach machinery WITHOUT
# touching the VMs: it only opens an SSH session that sleeps briefly (no apt,
# no reboot). Used to validate changes safely; not used in normal operation.
if [ "${REFRESH_SELFTEST:-0}" = "1" ]; then
    REMOTE_CMD='echo "[selftest] no changes will be made on this host"; sleep 45'
fi

POLL_SECS=30
MAX_WAIT_SECS=$((40 * 60))   # 40 min hard cap (GitLab can take ~15)
GRACE_SECS=180               # After ssh ends, allow this long for the VM to
                             # actually shut down before declaring FAILED.
                             # (GitLab's systemd shutdown can take ~60-90s.)

stamp() { date '+%H:%M:%S'; }

# State directory holds sentinel files (one per VM, written when its ssh subprocess exits)
STATE_DIR=$(mktemp -d /tmp/refresh-state.XXXXXX)
trap 'rm -rf "$STATE_DIR"' EXIT

# Per-VM log files (persistent across runs, in /tmp)
declare -A LOGS
for VM in "${VMS[@]}"; do
    LOGS[$VM]="/tmp/refresh-${VM}.log"
    : > "${LOGS[$VM]}"
done

# Preflight: record each VM's uptime BEFORE update (used to detect reboot completion)
# and the containers running on it (used by the service check after the run).
declare -A PRE_UPTIME
declare -A PRE_CTRS
echo "==> $(stamp) Pre-flight: recording current uptime of each VM..."
for VM in "${VMS[@]}"; do
    up=$(ssh "${PROBE_OPTS[@]}" "${SSH_USER}@${VM}" 'cat /proc/uptime | cut -d. -f1' 2>/dev/null || echo "")
    if [ -z "$up" ]; then
        echo "    ERROR: cannot SSH-probe $VM as ${SSH_USER}. Aborting." >&2
        exit 1
    fi
    PRE_UPTIME[$VM]=$up
    PRE_CTRS[$VM]=$(ssh "${PROBE_OPTS[@]}" "${SSH_USER}@${VM}" "$CTR_CMD" 2>/dev/null || echo "")
    printf "    %-15s  pre-uptime=%ss  running containers=%s\n" "$VM" "$up" "$(printf '%s' "${PRE_CTRS[$VM]}" | grep -c . || true)"
done
echo

# Launch parallel SSH (update + reboot) for each VM
echo "==> $(stamp) Launching parallel refresh on ${#VMS[@]} VMs..."
for VM in "${VMS[@]}"; do
    SENTINEL="$STATE_DIR/done-${VM}"
    (
        echo "=== refresh started $(stamp) on $VM ==="
        ssh "${SSH_OPTS[@]}" "${SSH_USER}@${VM}" "$REMOTE_CMD" </dev/null
        rc=$?
        echo "=== ssh subprocess exit=$rc at $(stamp) on $VM ==="
        # Sentinel: created AFTER ssh exits. The status loop uses its existence
        # (not PID checks) to know when each subshell is done.
        printf '%s\n' "$rc" > "$SENTINEL"
    ) >> "${LOGS[$VM]}" 2>&1 &
done

echo
echo "==> $(stamp) All ssh sessions launched. Live status begins below."
sleep 1

# ---------------------------------------------------------------------------
# Live status loop: redraws every POLL_SECS until every VM is DONE or FAILED.
# ---------------------------------------------------------------------------

TICK=0
START=$(date +%s)

# Detect if stdout is a real terminal (so we know whether to use `clear`)
IS_TTY=0
[ -t 1 ] && IS_TTY=1

render() {
    local elapsed_fmt vm status pad
    elapsed_fmt=$(printf "%02d:%02d" $((ELAPSED / 60)) $((ELAPSED % 60)))

    if [ "$IS_TTY" -eq 1 ]; then
        clear
    else
        printf '\n\n'
    fi

    cat <<HDR
================================================================
  refresh.sh   tick #$TICK   elapsed $elapsed_fmt   $(stamp)
================================================================
HDR

    for vm in "${VMS[@]}"; do
        status="${STATUSES[$vm]}"
        printf "\n  [%-8s] %s   (log: %s)\n" "$status" "$vm" "${LOGS[$vm]}"
        echo  "  ----------------------------------------------------------------"
        tail -n 4 "${LOGS[$vm]}" 2>/dev/null | sed 's/^/      /'
    done
    echo
}

declare -A STATUSES=()
# Initialize all to RUNNING; status loop will update on each tick
for VM in "${VMS[@]}"; do STATUSES[$VM]="RUNNING"; done

while true; do
    TICK=$((TICK + 1))
    NOW=$(date +%s)
    ELAPSED=$((NOW - START))

    all_terminal=1
    for VM in "${VMS[@]}"; do
        SENTINEL="$STATE_DIR/done-${VM}"
        cur="${STATUSES[$VM]}"

        # Don't re-probe terminal states
        if [ "$cur" = "DONE" ] || [ "$cur" = "FAILED" ]; then
            continue
        fi

        if [ ! -f "$SENTINEL" ]; then
            # SSH subshell still running -> RUNNING
            STATUSES[$VM]="RUNNING"
            all_terminal=0
            continue
        fi

        # SSH subshell has exited. Probe to determine final state.
        up=$(ssh "${PROBE_OPTS[@]}" "${SSH_USER}@${VM}" 'cat /proc/uptime | cut -d. -f1' 2>/dev/null || echo "")

        if [ -z "$up" ]; then
            # Unreachable -> reboot in progress
            STATUSES[$VM]="BOOTING"
            all_terminal=0
        elif [ "$up" -lt "${PRE_UPTIME[$VM]}" ] 2>/dev/null; then
            # Reachable with fresher uptime -> rebooted successfully
            STATUSES[$VM]="DONE"
        else
            # Reachable, uptime >= pre-update uptime. Two possibilities:
            #   (a) `init 6` just fired and the VM hasn't actually started
            #       tearing down sshd yet (typical race window: 5-90s).
            #   (b) apt failed before `init 6` could fire (real failure).
            # Tell them apart by how long ago the ssh subshell exited
            # (sentinel file's mtime captures that moment).
            sentinel_age=$(( $(date +%s) - $(stat -c %Y "$SENTINEL" 2>/dev/null || echo 0) ))
            if [ "$sentinel_age" -lt "$GRACE_SECS" ]; then
                STATUSES[$VM]="SHUTDOWN"
                all_terminal=0
            else
                STATUSES[$VM]="FAILED"
            fi
        fi
    done

    render

    if [ "$all_terminal" -eq 1 ]; then
        echo "================================================================"
        echo "  All VMs reached a terminal state. Final summary:"
        echo "================================================================"
        for VM in "${VMS[@]}"; do
            printf "    %-15s  %s\n" "$VM" "${STATUSES[$VM]}"
        done
        echo
        echo "  Logs: ${LOGS[${VMS[0]}]%/*}/refresh-<ip>.log"
        break
    fi

    if [ "$ELAPSED" -ge "$MAX_WAIT_SECS" ]; then
        echo "================================================================"
        echo "  TIMEOUT after ${MAX_WAIT_SECS}s. Non-terminal hosts:"
        echo "================================================================"
        for VM in "${VMS[@]}"; do
            s="${STATUSES[$VM]}"
            if [ "$s" != "DONE" ] && [ "$s" != "FAILED" ]; then
                printf "    %-15s  %s\n" "$VM" "$s"
            fi
        done
        break
    fi

    # Friendly "next refresh in N s" countdown -- skip if non-tty (no clear)
    if [ "$IS_TTY" -eq 1 ]; then
        for s in $(seq "$POLL_SECS" -1 1); do
            printf "\r  next refresh in %2ds (Ctrl-C to detach -- logs continue in /tmp)" "$s"
            sleep 1
        done
        printf "\r%-80s\r" ""
    else
        sleep "$POLL_SECS"
    fi
done

# Reap any leftover ssh subprocesses (sentinels exist, but processes may not be wait()ed)
wait 2>/dev/null || true

# ---------------------------------------------------------------------------
# SERVICE CHECK (phase22 F1): every container that was running before must be running again.
# Checked on DONE hosts (and on every host in REFRESH_SELFTEST, to exercise it without a reboot).
# ---------------------------------------------------------------------------
echo "================================================================"
echo "  Service check: containers running before the refresh must be running again (up to $((SVC_WAIT_SECS / 60)) min)"
echo "================================================================"
SVC_BAD=0
for VM in "${VMS[@]}"; do
    if [ "${STATUSES[$VM]}" != "DONE" ] && [ "${REFRESH_SELFTEST:-0}" != "1" ]; then
        printf "    %-15s  skipped (status %s)\n" "$VM" "${STATUSES[$VM]}"; continue
    fi
    want="${PRE_CTRS[$VM]}"
    if [ -z "$want" ]; then printf "    %-15s  ok (no containers before)\n" "$VM"; continue; fi
    svc_t0=$(date +%s)
    deadline=$(( svc_t0 + SVC_WAIT_SECS ))
    started=""
    while :; do
        now=$(ssh "${PROBE_OPTS[@]}" "${SSH_USER}@${VM}" "$CTR_CMD" 2>/dev/null || echo "")
        missing=$(comm -23 <(printf '%s\n' "$want" | grep .) <(printf '%s\n' "$now" | grep .) | tr '\n' ' ')
        [ -z "$missing" ] && break
        [ "$(date +%s)" -ge "$deadline" ] && break
        # $now empty = the VM or docker is not answering yet, so do not try to start anything.
        if [ -z "$started" ] && [ -n "$now" ] && [ $(( $(date +%s) - svc_t0 )) -ge "$SVC_START_AFTER" ]; then
            started="$missing"
            printf "    %-15s  ⚠️  did not come back by itself, starting: %s\n" "$VM" "$missing"
            echo "=== SERVICE CHECK $(stamp): docker start $missing ===" >> "${LOGS[$VM]}"
            ssh "${PROBE_OPTS[@]}" "${SSH_USER}@${VM}" "sudo -n docker start $missing" </dev/null >> "${LOGS[$VM]}" 2>&1 || true
        fi
        sleep 15
    done
    if [ -z "$missing" ] && [ -n "$started" ]; then
        printf "    %-15s  ok (%s containers back) - ⚠️  THIS SCRIPT HAD TO START: %s\n" "$VM" "$(printf '%s\n' "$want" | grep -c .)" "$started"
    elif [ -z "$missing" ]; then
        printf "    %-15s  ok (%s containers back)\n" "$VM" "$(printf '%s\n' "$want" | grep -c .)"
    else
        printf "    %-15s  🚨 NOT RUNNING after reboot: %s\n" "$VM" "$missing"
        echo "=== SERVICE CHECK FAILED $(stamp): not running: $missing ===" >> "${LOGS[$VM]}"
        SVC_BAD=1
    fi
done
echo

# Exit non-zero if any VM failed (1) or a service did not come back (2)
for VM in "${VMS[@]}"; do
    [ "${STATUSES[$VM]}" = "FAILED" ] && exit 1
done
[ "$SVC_BAD" -eq 1 ] && exit 2
exit 0
