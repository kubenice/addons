# KubeNice addons

Helm charts that add database engines to [KubeBlocks](https://github.com/apecloud/kubeblocks). They run the images that each project publishes itself.

| Addon | Versions | Topology | Backup | Images |
| --- | --- | --- | --- | --- |
| [mariadb](charts/mariadb) | 11.8.10, 11.4.14, 10.11.20 | One server, or a Galera cluster of 3 to 9 | Full, and any second between two backups | `public.ecr.aws/docker/library/mariadb`, `quay.io/prometheus/mysqld-exporter` |

`public.ecr.aws/docker/library` is where AWS publishes Docker's official images. All images are available for amd64 and arm64.

## Install

You need a cluster with KubeBlocks 1.0. We test with 1.0.2.

```sh
helm install kubenice-mariadb oci://ghcr.io/kubenice/charts/kubenice-mariadb \
  --version 1.2.0 --namespace kb-system
```

If [KubeNice](https://github.com/kubenice/kubenice) manages your cluster, install MariaDB from its console instead. KubeNice ships its own copy of the chart, and the two use the same object names.

Then create a database:

```yaml
apiVersion: apps.kubeblocks.io/v1
kind: Cluster
metadata:
  name: shop
spec:
  clusterDef: kubenice-mariadb
  topology: standalone
  terminationPolicy: Delete
  componentSpecs:
    - name: mariadb
      serviceVersion: "11.8.10"
      replicas: 1
      resources:
        requests: {cpu: 500m, memory: 1Gi}
        limits: {cpu: "1", memory: 1Gi}
      volumeClaimTemplates:
        - name: data
          spec:
            accessModes: [ReadWriteOnce]
            resources: {requests: {storage: 20Gi}}
```

It listens on `shop-mariadb:3306`. KubeBlocks generates the root password and keeps it in the Secret `shop-mariadb-account-root`.

### Several servers

For a database that stays up when a server fails, change the topology and the number of replicas:

```yaml
spec:
  clusterDef: kubenice-mariadb
  topology: galera
  componentSpecs:
    - name: mariadb
      replicas: 3   # or 5, 7, 9
```

Every server holds all the data. Applications still connect to `shop-mariadb:3306`, which leads to one server, the primary. When it fails, another one takes over. In our tests on a single machine that stopped writes for about two seconds, and no confirmed write was lost.

Use an odd number. The servers that remain need a majority to go on, so four survive the loss of one server, as three do.

Galera copies InnoDB tables only, and each table should have a primary key.

After a failure of all servers they compare their data, and the one with the newest starts first. For that they wait until all have answered. If one is lost for good, choose a server yourself. This prints the number of the last change on each server that waits:

```sh
kubectl logs shop-mariadb-0 -c mariadb | grep 'on disk'
```

Take the server with the highest number, here `shop-mariadb-1`. Changes that only the lost server had are gone.

```sh
kubectl exec shop-mariadb-1 -c mariadb -- \
  sed -i 's/^safe_to_bootstrap: .*/safe_to_bootstrap: 1/' /var/lib/mysql/data/grastate.dat
kubectl delete pod shop-mariadb-1
```

Do this only when the lost server can't come back by itself. If it ran on, you would have two databases.

### TLS

Add `tls: true` and `issuer: {name: KubeBlocks}` to the component. Clients can then encrypt their connections; the certificate authority is in the file `/tls/ca.crt` of each pod.

TLS covers clients only. The servers of a Galera cluster talk to each other without encryption, and so do the backup jobs. If someone could listen in on your cluster's network, encrypt it in the network plugin.

## Back up and restore

Since chart 1.2.0 every database writes binary logs, also without backups. They hold the changes of the last day and take that much space on the data volume.

You need a BackupRepo in KubeBlocks. This backs the database up every night and also copies its binary logs every minute:

```yaml
spec:
  backup:
    enabled: true
    repoName: my-repo
    method: mariadb-backup
    cronExpression: "0 18 * * *"
    retentionPeriod: 7d
    pitrEnabled: true
    continuousMethod: archive-binlog
```

A restore always makes a new database. To get the state at a given second, name the backup whose method is `archive-binlog`. For the state of a full backup, name that one and leave out `restorePointInTime`.

```yaml
apiVersion: operations.kubeblocks.io/v1alpha1
kind: OpsRequest
metadata:
  name: shop-restore
spec:
  clusterName: shop-copy   # the new database
  type: Restore
  restore:
    backupName: <backup>
    backupNamespace: default
    restorePointInTime: "2026-12-23T11:17:29Z"
    volumeRestorePolicy: Parallel
```

KubeBlocks calls the new database `Running` before the logs are replayed, and also when that fails. Wait until this prints `true`:

```sh
kubectl get component shop-copy-mariadb \
  -o 'jsonpath={.metadata.annotations.kubeblocks\.io/restore-done}'
```

If it doesn't, look for a failed step with `kubectl get restores.dataprotection.kubeblocks.io`.

## Update and remove

`helm upgrade` to a newer chart doesn't restart your databases. Each one stays on the definition it was created with, so the old definitions remain in the cluster after an update.

Upgrade a database like this, also to move it to the new chart. It restarts once; a Galera cluster restarts one server after another:

```yaml
apiVersion: operations.kubeblocks.io/v1alpha1
kind: OpsRequest
metadata:
  name: shop-upgrade
spec:
  clusterName: shop
  type: Upgrade
  upgrade:
    components:
      - componentName: mariadb
        serviceVersion: "11.8.10"
        componentDefinitionName: ""   # the newest one
```

Don't leave out `componentDefinitionName`: a version that is new in this chart can't be backed up on an older definition. MariaDB can't go back to an older version, so take a backup first.

Delete your databases before you run `helm uninstall`. The definitions that carry a chart version stay behind; you can delete them once no database or backup needs them.

## Check the signature

CI signs each chart with [cosign](https://github.com/sigstore/cosign):

```sh
cosign verify ghcr.io/kubenice/charts/kubenice-mariadb:1.2.0 \
  --certificate-identity https://github.com/kubenice/addons/.github/workflows/ci.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) explains how to add an engine or a version. The charts are licensed under [Apache-2.0](LICENSE).
