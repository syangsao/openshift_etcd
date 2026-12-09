[← Back to README](../README.md)

# Known Issues & Lessons Learned (luke cluster testing, 2026-10-05)

## Issue: Kubelet Fails to Start etcd Static Pod After Restore (OCP 4.22)

**Symptom**: After running `cluster-restore.sh` on the recovery host, the kubelet does not start the `restore-etcd` static pod. The API server remains unresponsive indefinitely.

**Root cause**: On OpenShift 4.22 (Kubernetes v1.35), the etcd static pod manifest uses projected volumes (secrets/configmaps) that require the API server to be running. This creates a chicken-and-egg problem: the kubelet cannot start the etcd pod without the API, and the API cannot start without etcd.

**Workaround 1 — ETCD_ETCDCTL_RESTORE mode**: Use the `ETCD_ETCDCTL_RESTORE=1` environment variable when running `cluster-restore.sh`. This mode uses `etcdctl snapshot restore` directly instead of creating a restore-etcd static pod:

```bash
ETCD_ETCDCTL_RESTORE=1 sudo -E /usr/local/bin/cluster-restore.sh /home/core/assets/backup
```

This bypasses the static pod mechanism entirely and restores the snapshot data directly. However, the kubelet still needs to start the original etcd-pod.yaml, which may also hit the same chicken-and-egg problem.

**Workaround 2 — Manual podman start (verified working on luke cluster)**: If the kubelet is stuck, manually start the etcd container using `podman` with host networking and SELinux shared labels. This was verified to restore API access:

```bash
# Run as root on the recovery node
ETCD_IMAGE="quay.io/openshift-release-dev/ocp-v4.0-art-dev@sha256:89e0f7620b82da448889c76bc3c49cbd6c456fe77c8ae41693b0b24169658670"
NODE_IP=$(hostname -I | awk '{print $1}')
ETCD_NAME=$(hostname)
HOST_CERTS="/etc/kubernetes/static-pod-resources/etcd-certs"
CONTAINER_CERTS="/etc/kubernetes/static-pod-certs"

# Step 1: Restore the snapshot data (if not already done by cluster-restore.sh)
mkdir -p /tmp/snap
cp /home/core/assets/backup/snapshot_*.db /tmp/snap/snapshot.db
rm -rf /var/lib/etcd && mkdir -p /var/lib/etcd
podman run --rm \
  -v /tmp/snap:/snap:ro,z \
  -v /var/lib/etcd:/var/lib/etcd:z \
  --entrypoint /usr/bin/etcdutl \
  "$ETCD_IMAGE" \
  snapshot restore /snap/snapshot.db \
    --name="$ETCD_NAME" \
    --initial-cluster="$ETCD_NAME=https://${NODE_IP}:2380" \
    --initial-cluster-token=openshift-etcd-restore \
    --initial-advertise-peer-urls="https://${NODE_IP}:2380" \
    --data-dir=/var/lib/etcd \
    --skip-hash-check=true

# Step 2: Start etcd with host networking and SELinux :z labels
podman run -d \
  --name etcd-manual \
  --network=host \
  -v /var/lib/etcd:/var/lib/etcd:z \
  -v "${HOST_CERTS}":"${CONTAINER_CERTS}":ro,z \
  --entrypoint /bin/sh \
  "$ETCD_IMAGE" \
  -c "exec etcd \
    --logger=zap \
    --log-level=info \
    --initial-advertise-peer-urls=https://${NODE_IP}:2380 \
    --listen-peer-urls=https://${NODE_IP}:2380 \
    --advertise-client-urls=https://${NODE_IP}:2379 \
    --listen-client-urls=https://127.0.0.1:2379,https://${NODE_IP}:2379 \
    --initial-cluster=${ETCD_NAME}=https://${NODE_IP}:2380 \
    --initial-cluster-state=new \
    --data-dir=/var/lib/etcd \
    --cert-file=${CONTAINER_CERTS}/secrets/etcd-all-certs/etcd-serving-${ETCD_NAME}.crt \
    --key-file=${CONTAINER_CERTS}/secrets/etcd-all-certs/etcd-serving-${ETCD_NAME}.key \
    --trusted-ca-file=${CONTAINER_CERTS}/configmaps/etcd-all-bundles/server-ca-bundle.crt \
    --client-cert-auth=true \
    --peer-cert-file=${CONTAINER_CERTS}/secrets/etcd-all-certs/etcd-peer-${ETCD_NAME}.crt \
    --peer-key-file=${CONTAINER_CERTS}/secrets/etcd-all-certs/etcd-peer-${ETCD_NAME}.key \
    --peer-trusted-ca-file=${CONTAINER_CERTS}/configmaps/etcd-all-bundles/server-ca-bundle.crt \
    --peer-client-cert-auth=true"

# Step 3: Verify etcd is healthy
podman exec etcd-manual etcdctl endpoint health \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=${CONTAINER_CERTS}/configmaps/etcd-all-bundles/server-ca-bundle.crt \
  --cert=${CONTAINER_CERTS}/secrets/etcd-all-certs/etcd-serving-${ETCD_NAME}.crt \
  --key=${CONTAINER_CERTS}/secrets/etcd-all-certs/etcd-serving-${ETCD_NAME}.key
```

**Key findings from manual recovery (2026-10-05)**:

1. **SELinux is the critical blocker**: The cert files have `kubernetes_file_t` SELinux context. Without the `:z` flag on the podman volume mount, etcd gets `permission denied` when reading certs. The `:z` flag relabels the files to a shared container context.

2. **Host networking is required**: The etcd process needs to bind to the node's IP address (e.g., `192.168.40.26:2380`). Without `--network=host`, the container can't assign that address and fails with `bind: cannot assign requested address`.

3. **Cert path mapping**: On the host, certs are at `/etc/kubernetes/static-pod-resources/etcd-certs/`. Inside the etcd container, they appear at `/etc/kubernetes/static-pod-certs/`. The podman mount must map host path to container path.

4. **`initial-cluster-state=new`** creates a fresh single-member cluster. This is correct for recovery from a snapshot restore. The etcd operator will scale up additional members once it detects the healthy single member.

5. **Do NOT remove the manual podman container** until the kubelet-managed etcd pod has started and taken over. Removing it releases ports 2379/2380, and if the kubelet hasn't started its own etcd pod yet, the API goes down again.

6. **The kubelet eventually starts the etcd static pod** on its own after ~15-20 minutes of retrying. The manual podman container is a bridge to get the API up faster. Once the kubelet-managed pod is running (check with `crictl ps | grep etcd`), the manual container can be safely removed.

7. **Independently restored snapshots on non-recovery nodes cause cluster ID mismatches**. If you restore the same snapshot on multiple nodes using `etcdutl snapshot restore` with different `--initial-cluster` values, each node gets a different cluster ID and they cannot form a cluster together. The correct approach is to let the etcd operator add members to the existing cluster, not to independently restore on each node.

## Issue: SSH Host Key Changes After Node Reboot

**Symptom**: `WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED` when SSHing to a node after it has been rebooted or re-provisioned.

**Fix**: Remove the old host key and re-add:
```bash
ssh-keygen -f ~/.ssh/known_hosts -R '<node_name>'
ssh core@<node_name>  # Re-add the new host key
```

## Issue: Backup Files Have Root-Only Permissions

**Symptom**: `scp` fails with `Permission denied` when copying backup files from a control plane node.

**Fix**: Use `sudo cat` to read the files and pipe to local:
```bash
ssh core@<node> 'sudo cat /home/core/assets/backup/snapshot_*.db' > ~/local/backup.db
```

## Recovering a Degraded Single-Member etcd Cluster (verified working, 2026-10-05)

After the restore test left the luke cluster with a single-member etcd (control01 only), the following procedure was used to recover all 3 members and clear the etcd operator's DEGRADED status:

**Step 1**: Wipe stale `/var/lib/etcd` data on the non-recovery nodes (if they have independently restored data with mismatched cluster IDs):
```bash
# On control02 and arbiter:
sudo rm -rf /var/lib/etcd && sudo mkdir -p /var/lib/etcd
```

**Step 2**: Restore the `etcd-pod.yaml` static pod manifest to `/etc/kubernetes/manifests/` on both nodes (if it was removed during the restore process):
```bash
# The manifest is typically backed up in /home/core/assets/manifests-stopped/
sudo cp /home/core/assets/manifests-stopped/etcd-pod.yaml /etc/kubernetes/manifests/
```

**Step 3**: Wait for the kubelet to start the etcd containers. The etcd process will detect the live cluster and match the cluster ID, then wait to be added as a member:
```bash
# Verify the etcd container is running and waiting:
sudo crictl ps | grep etcd
sudo crictl logs <etcd_container_id> | tail -5
# Expected output: "Live Cluster ID: [xxx], local: [xxx] ... member not found in member list"
```

**Step 4**: Manually add the missing members using `etcdctl` from the healthy node:
```bash
# From control01 (the healthy member), add each missing member:
oc exec -n openshift-etcd etcd-control01.syangsao.net -c etcd -- env -i \
  ETCDCTL_API=3 /usr/bin/etcdctl member add control02.syangsao.net \
    --endpoints=https://127.0.0.1:2379 \
    --cacert=/etc/kubernetes/static-pod-certs/configmaps/etcd-all-bundles/server-ca-bundle.crt \
    --cert=/etc/kubernetes/static-pod-certs/secrets/etcd-all-certs/etcd-serving-control01.syangsao.net.crt \
    --key=/etc/kubernetes/static-pod-certs/secrets/etcd-all-certs/etcd-serving-control01.syangsao.net.key \
    --peer-urls=https://<CONTROL02_IP>:2380

# Repeat for arbiter with its IP
```

**Step 5**: Verify all members are healthy:
```bash
oc exec -n openshift-etcd etcd-control01.syangsao.net -c etcd -- env -i \
  ETCDCTL_API=3 /usr/bin/etcdctl endpoint health \
    --endpoints=https://127.0.0.1:2379,https://<IP1>:2379,https://<IP2>:2379 \
    --cacert=/etc/kubernetes/static-pod-certs/configmaps/etcd-all-bundles/server-ca-bundle.crt \
    --cert=/etc/kubernetes/static-pod-certs/secrets/etcd-all-certs/etcd-serving-control01.syangsao.net.crt \
    --key=/etc/kubernetes/static-pod-certs/secrets/etcd-all-certs/etcd-serving-control01.syangsao.net.key
```

**Step 6**: Fix the etcd operator's DEGRADED status (static pod registration):

After steps 1-5, the etcd data plane is healthy (3/3 members) but the operator may still show `DEGRADED=True` with errors like:
- `GuardControllerDegraded: [Missing operand on node <node>]`
- `MissingStaticPodControllerDegraded: static pod "etcd" ... didn't show up, waited: 3m0s`

This happens because the kubelet started the etcd containers locally but failed to register the pod objects in the API. The fix is to **restart the kubelet** on the affected nodes to force a clean static pod registration cycle:
```bash
# On each node where the etcd pod isn't registered in the API:
sudo systemctl restart kubelet
```

After the kubelet restarts, it re-processes the static pod manifests and creates the pod objects in the API. The operator then detects the pods and clears the DEGRADED status.

> **Warning**: Do NOT use `oc patch etcd cluster` with `forceRedeploymentReason` to fix this. On a single-member or degraded cluster, the force redeployment can trigger the operator to restart etcd on the only healthy node, taking down the API entirely. The kubelet restart is safe because it doesn't touch the running etcd process — it just re-registers the pod object.

**Step 7**: Verify final state:
```bash
# All 3 etcd pods should be registered and running:
oc get pods -n openshift-etcd -l k8s-app=etcd
# Expected:
#   etcd-control01.syangsao.net   5/5   Running
#   etcd-control02.syangsao.net   5/5   Running
#   etcd-arbiter.syangsao.net     5/5   Running

# Operator should show DEGRADED=False:
oc get co etcd
```

**Result** (verified on luke cluster, 2026-10-05): All 3 etcd members healthy (~9ms), all pods registered in API, etcd operator DEGRADED=False. The operator showed PROGRESSING=True as it rolled out a new etcd revision — this is normal post-recovery behavior and completes on its own.
