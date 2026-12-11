#!/bin/bash
#
# setup_node_exporter.sh - Install Prometheus node_exporter as a systemd service (:9100)
#
# Usage (two steps, never curl | bash):
#   wget http://192.168.1.195/ubuntu/setup_node_exporter.sh
#   sudo bash setup_node_exporter.sh            # install / converge
#   sudo bash setup_node_exporter.sh --check    # report only, change nothing
#
# Phase 22 (Dec 11, 2026). Scraped by Prometheus on vm-monitoring-1 (.188).
# Idempotent: a second run must report "0 changes".
#
# WHY THE UPSTREAM BINARY, NOT apt prometheus-node-exporter:
#   noble ships 1.7.0; dashboard 1860 rev 46 is written against current metric names,
#   and the same binary + flags then run on Ubuntu VMs and the Debian PVE host alike.
#   It is pinned and sha256-verified, and refresh.sh will never move it.
#
# FLAGS THAT MATTER:
#   --collector.systemd --collector.processes  dashboard 1860 uses both
#   --collector.textfile.directory             zpool CAP etc. on the PVE host (*.prom files)
#   fs-types-exclude adds cifs/smb3/nfs        a dead NAS must not hang every host's scrape;
#                                              NAS capacity comes from pve-exporter instead
#
# ⛔ Do NOT run on .181 (GitLab's bundled node_exporter already owns :9100 — rebind it in
#    gitlab.rb instead), .186 (frozen) or .201-.205 (CKA, c03 reset point).

set -euo pipefail

VERSION=1.13.1
PORT=9100
BIN=/usr/local/bin/node_exporter
UNIT=/etc/systemd/system/node_exporter.service
TEXTFILE_DIR=/var/lib/node_exporter/textfile
URL_BASE="https://github.com/prometheus/node_exporter/releases/download/v${VERSION}"
TARBALL="node_exporter-${VERSION}.linux-amd64.tar.gz"

CHECK_ONLY=0
[ "${1:-}" = "--check" ] && CHECK_ONLY=1
[ "$EUID" -eq 0 ] || { echo "ERROR: run with sudo"; exit 1; }

CHANGES=0
ok()   { printf '  ok   %s\n' "$*"; }
need() { printf '  ->   %s\n' "$*"; CHANGES=$((CHANGES+1)); }
die()  { printf '  FAIL %s\n' "$*" >&2; exit 1; }

echo "== node_exporter ${VERSION} on $(hostname) =="

# 1. port must be ours or free
OWNER=$(ss -tlnpH "sport = :$PORT" 2>/dev/null | grep -oE 'users:\(\("[^"]+' | head -1 | sed 's/.*"//' || true)
if [ -n "$OWNER" ] && [ "$OWNER" != "node_exporter" ]; then
    die ":$PORT is owned by '$OWNER' - refusing (on GitLab, rebind its bundled exporter instead)"
fi

# 2. binary
HAVE=$([ -x "$BIN" ] && "$BIN" --version 2>&1 | grep -oE 'version [0-9.]+' | awk '{print $2}' || true)
if [ "$HAVE" = "$VERSION" ]; then ok "binary $VERSION"; else
    need "binary ${HAVE:-absent} -> $VERSION"
    if [ "$CHECK_ONLY" -eq 0 ]; then
        T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
        curl -fsSL -o "$T/$TARBALL" "$URL_BASE/$TARBALL"
        curl -fsSL -o "$T/sha256sums.txt" "$URL_BASE/sha256sums.txt"
        (cd "$T" && grep " $TARBALL\$" sha256sums.txt | sha256sum -c --quiet -) || die "sha256 mismatch for $TARBALL"
        tar -xzf "$T/$TARBALL" -C "$T"
        install -m 0755 "$T/node_exporter-${VERSION}.linux-amd64/node_exporter" "$BIN"
    fi
fi

# 3. user + textfile dir
id node_exporter >/dev/null 2>&1 && ok "user node_exporter" || {
    need "create system user node_exporter"
    [ "$CHECK_ONLY" -eq 1 ] || useradd --system --no-create-home --shell /usr/sbin/nologin node_exporter; }
[ -d "$TEXTFILE_DIR" ] && ok "textfile dir $TEXTFILE_DIR" || {
    need "create $TEXTFILE_DIR"
    [ "$CHECK_ONLY" -eq 1 ] || install -d -m 0755 "$TEXTFILE_DIR"; }

# 4. unit
WANT_UNIT=$(cat <<EOF
# Managed by setup_node_exporter.sh (home-lab-setup, Phase 22). Edit the script, not this file.
[Unit]
Description=Prometheus node_exporter
After=network-online.target
Wants=network-online.target

[Service]
User=node_exporter
Group=node_exporter
ExecStart=$BIN \\
  --web.listen-address=:$PORT \\
  --collector.systemd \\
  --collector.processes \\
  --collector.textfile.directory=$TEXTFILE_DIR \\
  --collector.filesystem.fs-types-exclude=^(autofs|binfmt_misc|bpf|cgroup2?|configfs|debugfs|devpts|devtmpfs|fusectl|hugetlbfs|iso9660|mqueue|nsfs|overlay|proc|procfs|pstore|rpc_pipefs|securityfs|selinuxfs|squashfs|erofs|sysfs|tracefs|cifs|smb3|nfs4?|fuse\\..*)\$
Restart=always
RestartSec=5
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=read-only
ReadOnlyPaths=/

[Install]
WantedBy=multi-user.target
EOF
)
if [ -f "$UNIT" ] && [ "$(cat "$UNIT")" = "$WANT_UNIT" ]; then ok "unit file current"; else
    need "write $UNIT"
    if [ "$CHECK_ONLY" -eq 0 ]; then printf '%s\n' "$WANT_UNIT" > "$UNIT"; systemctl daemon-reload; RESTART=1; fi
fi

# 5. enabled + running (restart if binary or unit changed)
if [ "$CHECK_ONLY" -eq 0 ]; then
    systemctl is-enabled --quiet node_exporter 2>/dev/null || { need "enable"; systemctl enable --quiet node_exporter; }
    if [ "${RESTART:-0}" = 1 ] || [ "$HAVE" != "$VERSION" ] || ! systemctl is-active --quiet node_exporter; then
        systemctl restart node_exporter
    fi
else
    systemctl is-enabled --quiet node_exporter 2>/dev/null && ok "enabled" || need "enable"
    systemctl is-active  --quiet node_exporter 2>/dev/null && ok "active"  || need "start"
fi

# 6. verify (live runs only)
if [ "$CHECK_ONLY" -eq 0 ]; then
    for _ in 1 2 3 4 5; do curl -fs "http://127.0.0.1:$PORT/metrics" -o /dev/null 2>/dev/null && break; sleep 1; done
    N=$(curl -fsS "http://127.0.0.1:$PORT/metrics" | grep -c '^node_' || true)
    [ "$N" -gt 100 ] && ok "serving :$PORT ($N node_* samples)" || die "not serving on :$PORT"
fi

echo "== $CHANGES change(s)$([ "$CHECK_ONLY" -eq 1 ] && echo ' needed (--check: nothing done)') =="
