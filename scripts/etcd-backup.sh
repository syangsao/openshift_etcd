#!/bin/bash
# etcd-backup.sh - Take an etcd backup from an OpenShift control plane node
# Usage: ./etcd-backup.sh <node_name> [output_dir]
#
# Prerequisites:
#   - oc CLI with cluster-admin access
#   - SSH access to the control plane node (user: core) is OPTIONAL; when
#     unreachable, the script falls back to oc-debug (API/kubelet) to pull files.
#   - No cluster-wide proxy (or set HTTP_PROXY/HTTPS_PROXY/NO_PROXY)

set -euo pipefail

NODE="${1:?Usage: $0 <node_name> [output_dir]}"
OUTPUT_DIR="${2:-~/etcd-backup/$(date +%Y%m%d)}"

echo "=== OpenShift etcd Backup ==="
echo "Node: ${NODE}"
echo "Output: ${OUTPUT_DIR}"
echo ""

# Step 1: Check proxy configuration
echo "[1/6] Checking proxy configuration..."
PROXY=$(oc get proxy cluster -o jsonpath='{.spec.httpProxy}' 2>/dev/null || echo "")
if [[ -n "$PROXY" ]]; then
    echo "  WARNING: Cluster-wide proxy is enabled."
    echo "  You will need to export HTTP_PROXY, HTTPS_PROXY, NO_PROXY in the debug shell."
fi

# Step 2: Create local output directory
echo "[2/6] Creating local output directory..."
mkdir -p "$OUTPUT_DIR"

# Step 3: Run backup on the control plane node
echo "[3/6] Running cluster-backup.sh on ${NODE}..."
oc debug --as-root "node/${NODE}" -q -- chroot /host /usr/local/bin/cluster-backup.sh /home/core/assets/backup

# Step 4: Detect transport and list backup files on the node
echo ""
echo "[4/6] Backup files on ${NODE}:"

# Prefer SSH when reachable; otherwise fall back to oc-debug (no SSH needed).
USE_SSH=false
if ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new "core@${NODE}" true >/dev/null 2>&1; then
    USE_SSH=true
    REMOTE_BACKUP_DIR="/home/core/assets/backup"
    echo "  Transport: SSH (core@${NODE})"
else
    REMOTE_BACKUP_DIR="/host/home/core/assets/backup"
    echo "  Transport: oc-debug (no SSH for core@${NODE}; using API/kubelet)"
fi

# Run a command on the node over the active transport, printing stdout.
node_run() {
    if [[ "$USE_SSH" == true ]]; then
        ssh "core@${NODE}" "$1"
    else
        oc debug node/${NODE} --as-root -q -- sh -c "$1"
    fi
}

# Copy a backup file (by basename) from the node into OUTPUT_DIR.
node_fetch() {
    local fname="$1"
    if [[ "$USE_SSH" == true ]]; then
        ssh "core@${NODE}" "sudo cat ${REMOTE_BACKUP_DIR}/${fname}" > "${OUTPUT_DIR}/${fname}"
    else
        oc debug node/${NODE} --as-root -q -- sh -c "base64 ${REMOTE_BACKUP_DIR}/${fname}" | base64 -d > "${OUTPUT_DIR}/${fname}"
    fi
}

node_run "ls -lh ${REMOTE_BACKUP_DIR}/"

# Step 5: Copy backup files to local machine
echo "[5/6] Copying backup files to ${OUTPUT_DIR}..."
SNAPFILE=$(node_run "ls ${REMOTE_BACKUP_DIR}/snapshot_*.db | tail -1" | xargs basename)
STATICFILE=$(node_run "ls ${REMOTE_BACKUP_DIR}/static_kuberesources_*.tar.gz | tail -1" | xargs basename)

echo "  Copying ${SNAPFILE}..."
node_fetch "${SNAPFILE}"

echo "  Copying ${STATICFILE}..."
node_fetch "${STATICFILE}"

# Step 6: Verify checksums match between node and local copies
echo "[6/6] Verifying local backup files:"
verify_file() {
    local fname="$1" remote_sum local_sum
    if [[ "$USE_SSH" == true ]]; then
        remote_sum=$(ssh "core@${NODE}" "sudo sha256sum ${REMOTE_BACKUP_DIR}/${fname}" | grep -oE '[0-9a-f]{64}' | head -1 || true)
    else
        remote_sum=$(oc debug node/${NODE} --as-root -q -- sh -c "sha256sum ${REMOTE_BACKUP_DIR}/${fname}" | grep -oE '[0-9a-f]{64}' | head -1 || true)
    fi
    local_sum=$(sha256sum "${OUTPUT_DIR}/${fname}" | awk '{print $1}')
    if [[ -z "$remote_sum" ]]; then
        echo "  WARN  ${fname}: could not read remote checksum; local=${local_sum}" >&2
    elif [[ "$remote_sum" == "$local_sum" ]]; then
        echo "  OK    ${fname}  ${local_sum}"
    else
        echo "  FAIL  ${fname}: checksum mismatch" >&2
        echo "        remote=${remote_sum}" >&2
        echo "        local =${local_sum}" >&2
        return 1
    fi
}
verify_file "${SNAPFILE}"
verify_file "${STATICFILE}"

ls -lh "${OUTPUT_DIR}/"
echo ""
echo "=== Backup complete ==="
echo "Files saved to: ${OUTPUT_DIR}"
echo ""
echo "IMPORTANT: Store these backups in a secure location outside the cluster."