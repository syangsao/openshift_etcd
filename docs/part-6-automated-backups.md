[← Back to README](../README.md)

# Part 6: Automated etcd Backups (Technology Preview)

> **WARNING**: Automated etcd backups are a **Technology Preview** feature. They require the `TechPreviewNoUpgrade` feature set, which **prevents minor version updates** and **cannot be disabled**. Do not use on production clusters.

## Enable the Feature Gate

```yaml
# enable-tech-preview-no-upgrade.yaml
apiVersion: config.openshift.io/v1
kind: FeatureGate
metadata:
  name: cluster
spec:
  featureSet: TechPreviewNoUpgrade
```

```bash
oc apply -f enable-tech-preview-no-upgrade.yaml
```

Verify the CRD is created:

```bash
oc get crd | grep backup
# backups.config.openshift.io
# etcdbackups.operator.openshift.io
```

## Single Automated Backup (Dynamic Storage)

```yaml
# etcd-backup-pvc.yaml
kind: PersistentVolumeClaim
apiVersion: v1
metadata:
  name: etcd-backup-pvc
  namespace: openshift-etcd
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 200Gi
  volumeMode: Filesystem
```

```yaml
# etcd-single-backup.yaml
apiVersion: operator.openshift.io/v1alpha1
kind: EtcdBackup
metadata:
  name: etcd-single-backup
  namespace: openshift-etcd
spec:
  pvcName: etcd-backup-pvc
```

```bash
oc apply -f etcd-backup-pvc.yaml
oc apply -f etcd-single-backup.yaml
```

## Recurring Automated Backups

```yaml
# etcd-recurring-backup.yaml
apiVersion: config.openshift.io/v1alpha1
kind: Backup
metadata:
  name: etcd-recurring-backup
spec:
  etcd:
    schedule: "20 4 * * *"
    timeZone: "UTC"
    pvcName: etcd-backup-pvc
    retentionPolicy:
      retentionType: RetentionNumber
      retentionNumber:
        maxNumberOfBackups: 5
```

```bash
oc create -f etcd-recurring-backup.yaml
oc get cronjob -n openshift-etcd
```

## Storing Backups on an NFS Share

The Red Hat docs recommend this exact setup when dynamic storage is unavailable: *"consider storing the backup data on an NFS share to make backup recovery more accessible."* There are two supported ways, depending on whether you want manual or automated backups.

> **Security note**: etcd snapshots contain all cluster state (secrets, tokens, TLS keys). If etcd encryption is enabled, the `static_kuberesources` file additionally contains the encryption keys — store it separately and protect both. Restrict NFS export access to control plane nodes only, and consider enabling Kerberos or IP-restricted exports on the NAS.

#### Option A: One-shot backup script (no TechPreview needed)

`scripts/etcd-backup-nfs.sh` mounts the NFS share on one control plane node as root and runs `/usr/local/bin/cluster-backup.sh` directly into the mount, so both files land on the share in one step (no `scp`). It also prunes old backups.

**Prerequisites**:
- NFS export reachable from the control plane node (port 2049), writable by root on the client
- Example NAS export: `/vol1/backup` with `root_squash` off (or squashed to a user you control)

**Steps**:

```bash
# From your workstation, logged in as cluster-admin.
#
# Mode 1 — script mounts the share itself (share not yet mounted on the node):
./scripts/etcd-backup-nfs.sh <node_name> <nfs_server> <nfs_export_path> [mount_point] [retention_count]
# luke example: NAS at 192.168.40.20 exporting /vcenter, keep newest 7
./scripts/etcd-backup-nfs.sh control01.syangsao.net 192.168.40.20 /vcenter/backup/openshift/luke /mnt/etcd-backup 7

# Mode 2 — share is already mounted on the node (--local-dir):
./scripts/etcd-backup-nfs.sh <node_name> --local-dir <absolute_path_on_node> [retention_count]
# luke example: NAS export already mounted at /nas/backup/openshift/luke on control01
./scripts/etcd-backup-nfs.sh control01.syangsao.net --local-dir /nas/backup/openshift/luke 7
```

**What the script does**:
1. Checks cluster-wide proxy config (warns if set)
2. Ensures the target dir exists on the node — mode 1: `oc debug --as-root node/<node>` → `chroot /host` → `mount -t nfs4 <server>:<export> <mount_point>`; mode 2: verifies the pre-mounted path
3. Runs `/usr/local/bin/cluster-backup.sh <mount_point>` — creates `snapshot_<ts>.db` and `static_kuberesources_<ts>.tar.gz` directly on the share
4. Lists the resulting files
5. Deletes backups beyond the retention count (newest kept), including paired static resource files

**Schedule it with cron** (on your workstation, as the user with `oc` access):

```bash
# crontab -e  — daily at 04:20, keep newest 7 (mode 2 example):
20 4 * * * cd /path/to/openshift_etcd && ./scripts/etcd-backup-nfs.sh control01.syangsao.net --local-dir /nas/backup/openshift/luke 7 >> ~/etcd-backup.log 2>&1
```

**Verify from the NAS side**:

```bash
ls -lh /vcenter/backup/openshift/luke/   # or wherever the export lives on the NAS
# snapshot_2026-11-18_042015.db              (e.g. 124 MB)
# static_kuberesources_2026-11-18_042015.tar.gz  (e.g. 85 KB)
```

**Unmount when done** (mode 1 only — the script leaves its mount in place so you can re-run or inspect):

```bash
oc debug --as-root -q node/control01.syangsao.net -- chroot /host umount /mnt/etcd-backup
```

#### Option B: Automated recurring backups via the Backup CR on an NFS PV (Technology Preview)

Fully automated: the etcd operator runs a cron job that writes to a PVC backed by your NFS share, with built-in retention. Requires the `TechPreviewNoUpgrade` feature gate — **not for production** (see warning in the manifests file).

All manifests are in [`manifests/nfs-etcd-backup.yaml`](manifests/nfs-etcd-backup.yaml): FeatureGate + PV (NFS) + PVC + recurring Backup CR.

```bash
# 1. Enable the feature gate (one time; blocks minor updates, cannot be disabled):
oc apply -f manifests/nfs-etcd-backup.yaml --dry-run=client   # sanity check first
oc apply -f manifests/nfs-etcd-backup.yaml

# 2. Wait for the CRDs to appear:
oc get crd | grep backup
# backups.config.openshift.io
# etcdbackups.operator.openshift.io

# 3. Verify the cron job was created and runs:
oc get cronjob -n openshift-etcd
oc get pvc -n openshift-etcd          # etcd-backup-pvc should be Bound

# 4. After a scheduled run (or force one by editing spec.etcd.schedule), check the share on the NAS:
ls -lh /vol1/backup/
```

Default schedule in the manifest: daily at **04:20 UTC**, retention **5** backups (`RetentionNumber`). Edit `manifests/nfs-etcd-backup.yaml` to change the NFS server/export, schedule, or retention before applying.

> **Known issue (per Red Hat docs)**: the operator may retain one backup more than configured; size-based retention can exceed the configured size by up to 10 GB.
