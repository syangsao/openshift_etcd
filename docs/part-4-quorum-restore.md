[← Back to README](../README.md)

# Part 4: Disaster Recovery — Restoring etcd Quorum (HA Clusters)

If the cluster has lost quorum (majority of control plane hosts down), you can restore quorum **without a backup** using the `quorum-restore.sh` script. This creates a new single-member etcd cluster from the local data directory on a recovery host.

> **WARNING**: You might experience data loss if the recovery host does not have all data replicated to it.

## Prerequisites

- SSH access to at least one healthy control plane node
- The cluster has lost quorum (API is read-only or unresponsive)

## Step 1: Select a Recovery Host

Pick a control plane host that is still running and has the most up-to-date etcd data.

## Step 2: Run quorum-restore.sh

On the recovery host, via SSH:

```bash
sudo -E /usr/local/bin/quorum-restore.sh
```

The script:
1. Stops the existing etcd static pod
2. Creates a new single-member etcd cluster from the local data directory
3. Starts the `restore-etcd` static pod

## Step 3: Verify Local etcd Container

```bash
sudo crictl ps --name '^etcd$'
```

## Step 4: Re-create Offline Nodes

For each offline control plane node, delete and re-create the machine (one at a time):

```bash
# Get the machine for an offline node
oc get machines -n openshift-machine-api -o wide

# Delete the machine (a new one is automatically provisioned)
oc delete machine <machine_name> -n openshift-machine-api

# Verify the new machine is created
oc get machines -n openshift-machine-api -o wide
```

> **Do NOT delete and re-create the machine for the recovery host.**

## Step 5: Wait for Recovery

```bash
oc adm wait-for-stable-cluster
# Can take up to 15 minutes
```
