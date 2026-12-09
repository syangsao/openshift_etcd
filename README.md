# OpenShift etcd Control Plane Backup & Restore

Step-by-step guide for backing up and restoring the OpenShift Container Platform control plane (etcd) data. Based on [Red Hat documentation](https://docs.redhat.com/en/documentation/openshift_container_platform/4.20/html/backup_and_restore/control-plane-backup-and-restore) and verified on a live cluster.

## Cluster Topology (luke test cluster)

| Node | Role | IP |
|------|------|----|
| control01.syangsao.net | control-plane, master, worker | 192.168.40.26 |
| control02.syangsao.net | control-plane, master, worker | 192.168.40.27 |
| arbiter.syangsao.net | arbiter | 192.168.40.25 |

- **OpenShift version**: 4.22.13 (Kubernetes v1.35.6)
- **etcd version**: 3.6.0
- **etcd members**: 3 (control01, control02, arbiter)
- **Proxy**: None configured
- **Machine API**: Yes (no ControlPlaneMachineSet)

> **Note**: This cluster uses an **arbiter** configuration (2 control plane nodes + 1 arbiter = 3 etcd members). The procedures below work for standard 3-node HA clusters as well. Adjust node names accordingly.

---

## Quick Start

Everything here runs from your workstation against a live cluster. Clone the repo and start with the helper scripts:

```bash
git clone https://github.com/syangsao/openshift_etcd.git
cd openshift_etcd
```

**Prerequisites**: `oc` CLI authenticated as `cluster-admin`; SSH access to the control plane nodes as `core` (required for restore and the restore test; backup falls back to `oc debug` when SSH is unreachable).

| Task | Command |
|------|---------|
| One-shot backup, copied off-node | `./scripts/etcd-backup.sh <node> [output_dir]` |
| Backup directly onto an NFS share | `./scripts/etcd-backup-nfs.sh <node> <nfs_server> <export> [mount_point] [retention]` |
| Rehearse a restore (simulated failure, non-prod only) | `./scripts/etcd-restore-test.sh <recovery_node> <non_recovery_nodes...>` |
| Recurring automated backups (TechPreview) | `oc apply -f manifests/nfs-etcd-backup.yaml` — see [Part 6](docs/part-6-automated-backups.md) |

The step-by-step procedures live in separate pages, linked below.

---

## Contents

| Guide | What it covers |
|-------|----------------|
| [Part 1 — Backing Up etcd Data](docs/part-1-backup.md) | Manual snapshot backup via `oc debug`/SSH, file verification, copy off-node |
| [Part 2 — Restoring to an Earlier Cluster State](docs/part-2-restore.md) | Full restore from backup (destructive, last resort) |
| [Part 3 — Testing the Restore Procedure](docs/part-3-restore-test.md) | Simulated-failure rehearsal (non-production only) |
| [Part 4 — Disaster Recovery: Restoring etcd Quorum](docs/part-4-quorum-restore.md) | Rebuild quorum with no backup (`quorum-restore.sh`) |
| [Part 5 — Replacing etcd Members](docs/part-5-member-replacement.md) | Planned maintenance and unhealthy-member replacement |
| [Part 6 — Automated etcd Backups](docs/part-6-automated-backups.md) | TechPreview recurring backups; one-shot and automated NFS options |
| [Known Issues & Lessons Learned](docs/known-issues.md) | Kubelet static-pod fix, root-only permissions, degraded single-member recovery |
| [SSH-less backup test (leia cluster)](LEIA-BACKUP-TEST-RESULTS.md) | `etcd-backup.sh` verified end-to-end without SSH access |

## Quick Reference

| Action | Command |
|--------|---------|
| Take etcd backup | `oc debug --as-root node/<node>` → `chroot /host` → `/usr/local/bin/cluster-backup.sh /home/core/assets/backup` |
| Backup etcd to NFS share | `./scripts/etcd-backup-nfs.sh <node> <nfs_server> <export_path> [mount_point] [retention]` |
| Automated backups to NFS (TechPreview) | `oc apply -f manifests/nfs-etcd-backup.yaml` |
| Restore from backup | `sudo -E /usr/local/bin/cluster-restore.sh /home/core/assets/backup` |
| Disable etcd on a node | `sudo -E /usr/local/bin/disable-etcd.sh` |
| Restore quorum (no backup) | `sudo -E /usr/local/bin/quorum-restore.sh` |
| Check etcd health | `oc rsh -n openshift-etcd <pod> etcdctl endpoint health` |
| List etcd members | `oc rsh -n openshift-etcd <pod> etcdctl member list -w table` |
| Force etcd redeployment | `oc patch etcd cluster -p='{"spec":{"forceRedeploymentReason":"recovery-'"$(date +%s)"'"}}' --type=merge` |
| Turn off quorum guard | `oc patch etcd/cluster --type=merge -p '{"spec":{"unsupportedConfigOverrides":{"useUnsupportedUnsafeNonHANonProductionUnstableEtcd":true}}}'` |
| Turn on quorum guard | `oc patch etcd/cluster --type=merge -p '{"spec":{"unsupportedConfigOverrides":null}}'` |
| Wait for cluster stability | `oc adm wait-for-stable-cluster` |
