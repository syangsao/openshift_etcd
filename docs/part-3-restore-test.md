[← Back to README](../README.md)

# Part 3: Testing the Restore Procedure (Simulated Failure)

Red Hat provides a documented procedure to test your restore workflow by simulating etcd failure on non-recovery nodes. **Only do this on a non-production cluster.**

## Prerequisites

- SSH access to all control plane hosts
- A recent etcd backup
- **Non-production cluster** (this is destructive)

## Step 1: Simulate etcd Failure on Non-Recovery Nodes

On each **non-recovery** node (control02 and arbiter in this example):

```bash
# Disable etcd
sudo /usr/local/bin/disable-etcd.sh

# Delete etcd variable data
sudo rm -rf /var/lib/etcd

# Disable the kubelet service
sudo systemctl disable kubelet.service --now
```

## Step 2: Verify Non-Recovery Nodes Are Not Ready

From your workstation:

```bash
oc get nodes
# control02 and arbiter should show NotReady
```

## Step 3: Restore from Backup

Follow [Part 2](part-2-restore.md) (Steps 1–10) to restore the cluster.

## Step 4: Re-enable kubelet on Non-Recovery Nodes

After the API responds and the restore is complete:

```bash
# On each non-recovery node:
ssh core@control02.syangsao.net 'sudo systemctl enable kubelet.service --now'
ssh core@arbiter.syangsao.net 'sudo systemctl enable kubelet.service --now'
```

## Step 5: Verify Full Recovery

```bash
oc get nodes
# All nodes should be Ready

oc get pods -n openshift-etcd
# All etcd pods should be Running
```
