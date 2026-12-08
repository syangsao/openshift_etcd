# etcd Backup Test Results — leia Cluster

**Verdict: PASS** — `scripts/etcd-backup.sh` completed an end-to-end etcd backup
on the leia cluster with **no SSH access** to the control plane node, using the
`oc debug` (API/kubelet) fallback transport. All integrity checks passed.

- **Date:** 2026-12-08
- **Script under test:** `scripts/etcd-backup.sh` (commit `9fdfa92`, "Add oc-debug fallback and checksum verification to etcd-backup.sh")
- **Cluster:** leia — OpenShift 4.22.8, kube context `admin`
- **Node:** `leia-jnjbs-master-0` — Ready, control-plane,master; RHCOS 9.8.20260727-0 (Plow), v1.35.6, internal IP 192.168.40.152
- **SSH route:** none — `core@leia-jnjbs-master-0` fails DNS resolution ("Temporary failure in name resolution"), forcing the oc-debug fallback
- **Workstation tools:** `oc` (cluster-admin), `base64`, `sha256sum`, `tar`

## Result Summary

| Check | Outcome |
|-------|---------|
| Script exit code | 0 |
| Wall time | ~28 s (incl. snapshot creation) |
| Transport selected | oc-debug (SSH hostname unresolvable) |
| Snapshot checksum, node vs local | OK |
| Static resources checksum, node vs local | OK |
| Independent sha256 recount | matches script-reported values |
| tar archive integrity (`tar -tzf`) | OK (exit 0, full listing) |

Artifacts produced on the node: `snapshot_2026-12-08_191228.db` and
`static_kuberesources_2026-12-08_191228.tar.gz` in `/home/core/assets/backup/`.
Local copies were written to `/tmp/etcd-backup-leia-doc/` (temporary — move to
durable storage outside the cluster).

## Steps Performed

### Step 0: Preflight

```bash
oc config current-context        # -> admin (points at the leia API)
oc get node leia-jnjbs-master-0  # -> Ready, control-plane,master
oc get clusterversion version -o jsonpath='{.status.desired.version}'  # -> 4.22.8

# Confirm SSH is unreachable (this is what forces the oc-debug fallback):
ssh -o BatchMode=yes -o ConnectTimeout=8 core@leia-jnjbs-master-0 true
# ssh: Could not resolve hostname leia-jnjbs-master-0: Temporary failure in name resolution
```

### Step 1: Run the Backup Script

```bash
./scripts/etcd-backup.sh leia-jnjbs-master-0 /tmp/etcd-backup-leia-doc
```

What each step did during this run:

| Script step | Action | Observed result |
|---|---|---|
| [1/6] | `oc get proxy cluster` | no proxy configured; no warning printed |
| [2/6] | `mkdir -p` output dir | `/tmp/etcd-backup-leia-doc` created |
| [3/6] | `oc debug --as-root node/leia-jnjbs-master-0 -q -- chroot /host /usr/local/bin/cluster-backup.sh /home/core/assets/backup` | `snapshot_2026-12-08_191228.db` + `static_kuberesources_2026-12-08_191228.tar.gz` created on the node; etcd reports revision 54048163, 5588 keys; cluster-backup.sh validates the snapshot itself |
| [4/6] | SSH probe fails → transport = `oc debug`; lists `/host/home/core/assets/backup/` | sees all snapshots incl. the new one |
| [5/6] | discover newest files (`ls <dir>/snapshot_*.db \| tail -1`, same for static); fetch each via `oc debug ... sh -c 'base64 <file>' \| base64 -d > <local>` | both files copied locally |
| [6/6] | remote `sha256sum` (via oc debug) vs local `sha256sum` | `OK` for both files |

Key output lines:

```
[4/6] Backup files on leia-jnjbs-master-0:
  Transport: oc-debug (no SSH for core@leia-jnjbs-master-0; using API/kubelet)
...
[6/6] Verifying local backup files:
  OK    snapshot_2026-12-08_191228.db  753a979295617118920072334982e69d0dbd1678fdbc402edeb8482d53b8c0c6
  OK    static_kuberesources_2026-12-08_191228.tar.gz  0ce2202ed8f7969ed1ea7be5eae95b784cdc3e13d964dece51079e1bbf7ba3e4
=== Backup complete ===
```

### Step 2: Independent Post-Run Verification (outside the script)

```bash
cd /tmp/etcd-backup-leia-doc

# 1. Recompute checksums independently — must match the values printed by step 6:
sha256sum snapshot_2026-12-08_191228.db static_kuberesources_2026-12-08_191228.tar.gz
# 753a9792...  snapshot_2026-12-08_191228.db
# 0ce2202e...  static_kuberesources_2026-12-08_191228.tar.gz

# 2. Prove the static-resources archive is not truncated:
tar -tzf static_kuberesources_2026-12-08_191228.tar.gz   # exit 0, full listing
```

Note: cluster-backup.sh logs `"totalSize":67006464` — that is etcd's logical data
size metric, not the file size on disk (~64 MiB including bolt overhead). Do not
compare the two as an integrity check; the SHA-256 comparison is the check.

## Additional Verification Context

- The checksum **mismatch** branch was proven separately with a tamper test: a
  corrupted local copy produced `FAIL` and a nonzero exit.
- The **SSH transport** path (the original primary path) was verified separately
  against `control01.syangsao.net`: listing, glob-based filename discovery,
  `sudo cat` fetch (80 MB), and `sudo sha256sum` verification — all OK.