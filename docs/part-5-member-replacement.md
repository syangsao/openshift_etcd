[← Back to README](../README.md)

# Part 5: Replacing etcd Members

## Replacing a Healthy etcd Member

For planned hardware maintenance. Take an etcd backup first.

1. List control plane machines:
   ```bash
   oc get machines -l machine.openshift.io/cluster-api-machine-role=master -n openshift-machine-api
   ```

2. Delete the machine (one at a time):
   ```bash
   oc delete machine <machine_name> -n openshift-machine-api
   ```

3. Monitor:
   ```bash
   oc get machines -l machine.openshift.io/cluster-api-machine-role=master -n openshift-machine-api -o wide
   oc get clusteroperator etcd
   oc get nodes -l node-role.kubernetes.io/control-plane
   ```

4. Verify etcd health:
   ```bash
   oc rsh -n openshift-etcd <etcd_pod_name>
   etcdctl endpoint health
   etcdctl member list -w table
   ```

## Replacing an Unhealthy etcd Member

1. Identify the unhealthy member:
   ```bash
   oc get etcd -o=jsonpath='{range .items[0].status.conditions[?(@.type=="EtcdMembersAvailable")]}{.message}{"\n"}{end}'
   ```

2. Determine the state (machine stopped, node NotReady, or pod crashlooping)

3. Follow the appropriate procedure from the [Red Hat documentation](https://docs.redhat.com/en/documentation/openshift_container_platform/4.20/html/backup_and_restore/control-plane-backup-and-restore#replacing-unhealthy-etcd-member_replacing-unhealthy-etcd-member)
