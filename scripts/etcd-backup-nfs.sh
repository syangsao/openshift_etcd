#!/bin/bash
# etcd-backup-nfs.sh - Back up OpenShift etcd and store the backup on an NFS share.
#
# Usage: ./etcd-backup-nfs.sh <node_name> <nfs_server> <nfs_export_path> [mount_point] [retention_count]
#        ./etcd-backup-nfs.sh <node_name> --local-dir <absolute_path_on_node> [retention_count]
#
# Example (luke cluster, NAS export /vol1/backup):
#   ./etcd-backup-nfs.sh control01.syangsao.net 192.168.40.10 /vol1/backup /mnt/etcd-backup 7
#
# Example (share already mounted on the node, e.g. /nas/backup/openshift/luke):
#   ./etcd-backup-nfs.sh control01.syangsao.net --local-dir /nas/backup/openshift/luke 7
#
# What it does:
#   1. Verifies the cluster-wide proxy configuration (warns if set).
#   2. Ensures the NFS share is available at MOUNT_POINT on the control plane node
#      (mounts it as root via oc debug --as-root, or verifies an existing local dir).
#   3. Runs /usr/local/bin/cluster-backup.sh directly into the mounted export, so the
#      snapshot and static pod resources land on the NFS share in one step - no scp needed.
#   4. Verifies the two backup files (snapshot_*.db + static_kuberesources_*.tar.gz).
#   5. Prunes old backups beyond RETENTION_COUNT (newest kept).
#
# The mount is left in place on the node so you can re-run the script or inspect the share;
# unmount manually when done:
#   oc debug --as-root -q node/<node_name> -- chroot /host umount <mount_point>
#
# Prerequisites:
#   - oc CLI with cluster-admin access
#   - NFS share reachable from the control plane node (port 2049), OR already mounted there (--local-dir)
#   - The share must be writable by root on the client (no root_squash, or squash to a user you control)

set -euo pipefail

NODE="${1:?Usage: $0 <node_name> <nfs_server> <nfs_export_path> [mount_point] [retention_count]}"

NFS_SERVER=""
NFS_EXPORT=""
if [[ "${2:-}" == "--local-dir" ]]; then
    # Share is already mounted on the node; use the local path directly.
    MOUNT_POINT="${3:?Usage: $0 <node_name> --local-dir <absolute_path_on_node> [retention_count]}"
    RETENTION_COUNT="${4:-7}"
else
    NFS_SERVER="${2:?Missing nfs_server (or --local-dir <path>)}"
    NFS_EXPORT="${3:?Missing nfs_export_path (must start with /)}"
    MOUNT_POINT="${4:-/mnt/etcd-backup-$(basename "$NODE")}"
    RETENTION_COUNT="${5:-7}"
fi

if [[ ! "$MOUNT_POINT" =~ ^/ ]]; then
    echo "ERROR: mount point must be an absolute path (e.g. /mnt/etcd-backup)" >&2
    exit 1
fi
if [[ -n "$NFS_EXPORT" && ! "$NFS_EXPORT" =~ ^/ ]]; then
    echo "ERROR: nfs_export_path must be an absolute path (e.g. /vol1/backup)" >&2
    exit 1
fi

echo "=== OpenShift etcd Backup to NFS ==="
echo "Node:          ${NODE}"
if [[ -n "$NFS_SERVER" ]]; then
    echo "NFS server:    ${NFS_SERVER}:${NFS_EXPORT}"
else
    echo "Target:        already-mounted local dir (no mount step)"
fi
echo "Mount point:   ${MOUNT_POINT} (on node)"
echo "Retention:     keep newest ${RETENTION_COUNT} backups"
echo ""

# [1/5] Proxy check (backup runs on the node; only informational here)
echo "[1/5] Checking proxy configuration..."
PROXY=$(oc get proxy cluster -o jsonpath='{.spec.httpProxy}' 2>/dev/null || echo "")
if [[ -n "$PROXY" ]]; then
    echo "  WARNING: Cluster-wide proxy is enabled (${PROXY})."
    echo "  If the backup fails on DNS/proxy issues, export HTTP_PROXY/HTTPS_PROXY/NO_PROXY in the debug shell before running."
fi

# Remote helper: run a command as root on the node via oc debug --as-root
remote() {
    local script="$1"
    oc debug --as-root -q "node/${NODE}" -- chroot /host bash -c "$script"
}

# [2/5] Ensure the target dir is available on the node (mount if needed)
if [[ -n "$NFS_SERVER" ]]; then
    echo "[2/5] Mounting ${NFS_SERVER}:${NFS_EXPORT} at ${MOUNT_POINT} on ${NODE}..."
    remote "set -e
mkdir -p '${MOUNT_POINT}'
if mountpoint -q '${MOUNT_POINT}'; then
    echo '  already mounted'
else
    mount -t nfs4 -o rw,hard,intr,rsize=1048576,wsize=1048576 '${NFS_SERVER}:${NFS_EXPORT}' '${MOUNT_POINT}'
    echo '  mounted'
fi
df -h '${MOUNT_POINT}'"
else
    echo "[2/5] Verifying pre-mounted dir ${MOUNT_POINT} on ${NODE}..."
    remote "set -e
[ -d '${MOUNT_POINT}' ] || { echo 'ERROR: ${MOUNT_POINT} does not exist on ${NODE}' >&2; exit 1; }
df -h '${MOUNT_POINT}'"
fi

# [3/5] Run the backup directly into the mount
echo "[3/5] Running cluster-backup.sh into ${MOUNT_POINT} on ${NODE}..."
remote "set -e
/usr/local/bin/cluster-backup.sh '${MOUNT_POINT}'"

# [4/5] Verify the backup files
echo ""
echo "[4/5] Backup files on NFS share:"
remote "ls -lh '${MOUNT_POINT}/'"

# [5/5] Prune old backups (keep newest RETENTION_COUNT snapshots)
echo ""
echo "[5/5] Pruning backups older than the newest ${RETENTION_COUNT}..."
remote "set -e
cd '${MOUNT_POINT}'
mapfile -t old < <(ls -1t snapshot_*.db 2>/dev/null | tail -n +$((RETENTION_COUNT + 1)))
if [ \${#old[@]} -eq 0 ]; then
    echo '  nothing to prune'
else
    for snap in \"\${old[@]}\"; do
        ts=\"\${snap#snapshot_}\"; ts=\"\${ts%.db}\"
        echo \"  removing \${snap} and static_kuberesources_\${ts}.tar.gz\"
        rm -f \"\${snap}\" \"static_kuberesources_\${ts}.tar.gz\"
    done
fi
echo '  remaining backups:'
ls -1t snapshot_*.db | sed 's/^/    /'"

echo ""
echo "=== Backup complete ==="
if [[ -n "$NFS_SERVER" ]]; then
    echo "Backups are on ${NFS_SERVER}:${NFS_EXPORT} (mounted at ${MOUNT_POINT} on ${NODE})."
    echo "The mount is left in place; unmount when done:"
    echo "  oc debug --as-root -q node/${NODE} -- chroot /host umount ${MOUNT_POINT}"
else
    echo "Backups are in ${MOUNT_POINT} on ${NODE}."
fi
