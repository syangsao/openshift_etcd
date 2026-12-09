[← Back to README](../README.md)

# Part 2: Restoring to an Earlier Cluster State

> **WARNING**: Restoring to an earlier cluster state is a **destructive and destabilizing** action. It takes the cluster back in time, causing all clients to experience a conflicting, parallel history. This can cause Operator churn, PV tracking issues, and in extreme cases, workload deletion or machine reimaging. **Use only as a last resort.**

## When to Use Restore

- The cluster has lost the majority of control plane hosts and quorum
- An administrator has deleted something critical and must restore

If you can retrieve data using the Kubernetes API server, etcd is available and you should **not** restore from backup.

## Prerequisites

- `cluster-admin` access via certificate-based `kubeconfig`
- SSH access to **all** control plane hosts (user `core`)
- A backup directory containing both files:
  - `snapshot_<datetimestamp>.db`
  - `static_kuberesources_<datetimestamp>.tar.gz`
- A healthy control plane host to use as the recovery host

## Step 1: Select a Recovery Host

Pick one control plane node as the recovery host. This example uses `control01`. The other nodes (control02, arbiter) are non-recovery nodes.

## Step 2: Establish SSH Connectivity to ALL Control Plane Nodes

**Critical**: `kube-apiserver` becomes inaccessible after the restore starts. You **must** have active SSH sessions to every control plane node before proceeding. Open separate terminals for each node:

```bash
# Terminal 1 - Recovery host
ssh core@control01.syangsao.net

# Terminal 2 - Non-recovery node 1
ssh core@control02.syangsao.net

# Terminal 3 - Non-recovery node 2 (arbiter)
ssh core@arbiter.syangsao.net
```

> **If you do not complete this step, you will lose access to the control plane hosts and be unable to recover the cluster.**

## Step 3: Disable etcd on ALL Control Plane Nodes

On **each** control plane node (all three terminals), run:

```bash
sudo -E /usr/local/bin/disable-etcd.sh
```

**Expected output** (on each node):

```
...stopping etcd-pod.yaml
Waiting for container etcd to stop
............................complete
Waiting for container etcdctl to stop
..complete
Waiting for container etcd-metrics to stop
complete
Waiting for container etcd-readyz to stop
complete
Waiting for container etcd-rev to stop
complete
```

## Step 4: Copy Backup to Recovery Host

On the **recovery host** (control01), copy the backup directory:

```bash
# From your workstation, copy the backup files to the recovery host:
ssh core@control01.syangsao.net 'sudo mkdir -p /home/core/assets/backup && sudo chown core:core /home/core/assets/backup'

# Copy snapshot (adjust filenames to match your backup)
ssh core@control01.syangsao.net 'sudo tee /home/core/assets/backup/snapshot_2026-10-05_135414.db > /dev/null' \
  < ~/etcd-backup/luke/snapshot_2026-10-05_135414.db

# Copy static resources
ssh core@control01.syangsao.net 'sudo tee /home/core/assets/backup/static_kuberesources_2026-10-05_135414.tar.gz > /dev/null' \
  < ~/etcd-backup/luke/static_kuberesources_2026-10-05_135414.tar.gz

# Verify
ssh core@control01.syangsao.net 'ls -lh /home/core/assets/backup/'
```

## Step 5: Run the Restore Script on the Recovery Host

On the **recovery host** (control01), run:

```bash
sudo -E /usr/local/bin/cluster-restore.sh /home/core/assets/backup
```

**Expected output** (verified on luke cluster):

```
1fc64843404579a5c8d4f986de0f65fc6a096d1a7626f901f5000da9c44e5d55
etcdctl version: 3.6.13
API version: 3.6
{"hash":1366634493,"revision":15633790,"totalKey":8403,"totalSize":129986560,"version":"3.6.0"}
...stopping etcd-pod.yaml
Waiting for container etcd to stop
...........................complete
Waiting for container etcdctl to stop
..complete
Waiting for container etcd-metrics to stop
complete
Waiting for container etcd-readyz to stop
complete
Waiting for container etcd-rev to stop
complete
Moving etcd data-dir /var/lib/etcd/member to /var/lib/etcd-backup
starting restore-etcd static pod
==============================================================================
SNAPSHOT RESTORE COMPLETED
==============================================================================
NEXT STEPS: Monitor the rollout from a system with 'oc' access:
1. Check if the etcd operator completes the rollout successfully:
    $ oc adm wait-for-stable-cluster  # OR oc get co/etcd -w
...
```

The script:
1. Validates the snapshot
2. Stops the existing etcd static pod
3. Moves the old etcd data to `/var/lib/etcd-backup`
4. Extracts the backup's static pod resources
5. Copies the snapshot to the backup directory
6. Starts a `restore-etcd` static pod that performs the snapshot restore

## Step 6: Monitor Recovery

From your workstation (with `oc` access):

```bash
# Wait for the cluster to stabilize (can take up to 15 minutes)
oc adm wait-for-stable-cluster

# OR monitor the etcd operator
oc get co/etcd -w
```

## Step 7: Turn Off the Quorum Guard

Once the API responds, disable the etcd Operator quorum guard so it can roll out the remaining members:

```bash
oc patch etcd/cluster --type=merge \
  -p '{"spec": {"unsupportedConfigOverrides": {"useUnsupportedUnsafeNonHANonProductionUnstableEtcd": true}}}'
```

## Step 8: Monitor Recovery Again

```bash
oc adm wait-for-stable-cluster
```

## Step 9: Re-enable the Quorum Guard

Once fully recovered, re-enable the quorum guard:

```bash
oc patch etcd/cluster --type=merge \
  -p '{"spec": {"unsupportedConfigOverrides": null}}'
```

Verify it was removed:

```bash
oc get etcd/cluster -o yaml | grep unsupportedConfigOverrides
# Should return nothing (or be absent)
```

## Step 10: Verify Recovery

```bash
# Check all nodes are Ready
oc get nodes

# Check etcd pods are running
oc get pods -n openshift-etcd -l k8s-app=etcd

# Check etcd member health
oc rsh -n openshift-etcd etcd-control01.syangsao.net etcdctl endpoint health

# Check etcd members (should show 3 members)
oc rsh -n openshift-etcd etcd-control01.syangsao.net etcdctl member list -w table

# Check all cluster operators are available
oc get clusteroperators
```

## Troubleshooting: Force Redeployment

If the etcd static pods are not rolling out, force a redeployment:

```bash
oc patch etcd cluster \
  -p='{"spec": {"forceRedeploymentReason": "recovery-'"$(date --rfc-3339=ns)"'"}}' \
  --type=merge
```

## Troubleshooting: Manually Restart Static Pods

If `/var/lib/etcd/revision.json` is not being re-created on the recovery host:

```bash
ssh core@control01.syangsao.net 'sudo mv /etc/kubernetes/manifests/etcd-pod.yaml /tmp/ && sleep 30 && sudo mv /tmp/etcd-pod.yaml /etc/kubernetes/manifests/'
```
