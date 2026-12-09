[← Back to README](../README.md)

# Part 1: Backing Up etcd Data

## Prerequisites

- `cluster-admin` access via `oc` CLI
- SSH access to control plane nodes (user `core`) — **optional for backup**:
  `scripts/etcd-backup.sh` auto-detects transport and falls back to `oc debug`
  (API/kubelet) when SSH is unreachable. SSH is still required for the manual
  steps below and for restore ([Part 2](part-2-restore.md)).
- No cluster-wide proxy (if proxy is enabled, export `HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY` in the debug shell)

## Step 1: Verify Proxy Configuration

```bash
oc get proxy cluster -o yaml | grep -E 'httpProxy|httpsProxy|noProxy'
```

If all fields are empty/null, no proxy is configured and you can skip the proxy export step.

## Step 2: Start a Debug Session on a Control Plane Node

Pick **one** control plane node (do NOT run backup on every node). This example uses `control01`:

```bash
oc debug --as-root node/control01.syangsao.net
```

You will get a root shell prompt.

## Step 3: Chroot to the Host

```bash
chroot /host
```

## Step 4 (Optional): Export Proxy Variables

Only if cluster-wide proxy is enabled:

```bash
export HTTP_PROXY=http://<your_proxy.example.com>:8080
export HTTPS_PROXY=https://<your_proxy.example.com>:8080
export NO_PROXY=<example.com>
```

## Step 5: Run the Backup Script

```bash
/usr/local/bin/cluster-backup.sh /home/core/assets/backup
```

**Expected output** (verified on luke cluster):

```
found latest kube-apiserver: /etc/kubernetes/static-pod-resources/kube-apiserver-pod-15
found latest kube-controller-manager: /etc/kubernetes/static-pod-resources/kube-controller-manager-pod-7
found latest kube-scheduler: /etc/kubernetes/static-pod-resources/kube-scheduler-pod-7
found latest etcd: /etc/kubernetes/static-pod-resources/etcd-pod-9
f876660fc8070aa47c55ee74038a0576ec144c7613edc0e19efe3cfa766437ef
etcdctl version: 3.6.13
API version: 3.6
{"level":"info","ts":"2026-10-05T13:54:15.735916Z",...,"msg":"created temporary db file",...}
{"level":"info",...,"msg":"fetched snapshot","endpoint":"https://192.168.40.26:2379","size":"130 MB",...}
Snapshot saved at /home/core/assets/backup/snapshot_2026-10-05_135414.db
Server version 3.6.0
{"hash":1366634493,"revision":15633790,"totalKey":8403,"totalSize":129986560,"version":"3.6.0"}
snapshot db and kube resources are successfully saved to /home/core/assets/backup
```

## Step 6: Verify Backup Files

Exit the debug session (`exit` twice), then verify the files on the node:

```bash
ssh core@control01.syangsao.net 'ls -lh /home/core/assets/backup/'
```

**Expected output**:

```
total 125M
-rw-------. 1 root root 124M Oct  5 13:54 snapshot_2026-10-05_135414.db
-rw-------. 1 root root  85K Oct  5 13:54 static_kuberesources_2026-10-05_135414.tar.gz
```

Two files are created:
- `snapshot_<timestamp>.db` — the etcd snapshot (validated by the script)
- `static_kuberesources_<timestamp>.tar.gz` — static pod resources + encryption keys (if etcd encryption is enabled)

> **Security note**: If etcd encryption is enabled, store the `static_kuberesources` file separately from the snapshot. It contains the encryption keys.

## Step 7: Copy Backup Off-Node

The backup files are root-owned with `0600` permissions. Use `sudo cat` to copy them:

```bash
# Create local directory
mkdir -p ~/etcd-backup/luke

# Copy snapshot (124 MB)
ssh core@control01.syangsao.net 'sudo cat /home/core/assets/backup/snapshot_2026-10-05_135414.db' \
  > ~/etcd-backup/luke/snapshot_2026-10-05_135414.db

# Copy static resources (85 KB)
ssh core@control01.syangsao.net 'sudo cat /home/core/assets/backup/static_kuberesources_2026-10-05_135414.tar.gz' \
  > ~/etcd-backup/luke/static_kuberesources_2026-10-05_135414.tar.gz

# Verify
ls -lh ~/etcd-backup/luke/
```

> **Important**: Store backups in a secure location outside the OpenShift cluster. Do not keep them only on control plane nodes.

## Backup Best Practices

- Take backups during non-peak hours (high I/O cost)
- Take a backup before every cluster update
- Use the same z-stream release for restore (e.g., 4.22.13 backup → 4.22.13 restore)
- Do NOT take a backup before the first certificate rotation completes (24h after install)
