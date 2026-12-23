# KubeNice addons

Helm charts that add database engines to [KubeBlocks](https://github.com/apecloud/kubeblocks). They run the images that each project publishes itself.

| Addon | Versions | Topology | Backup | Images |
| --- | --- | --- | --- | --- |
| [mariadb](charts/mariadb) | 11.8.10, 11.4.14, 10.11.20 | One instance | Full, with `mariadb-backup` | `public.ecr.aws/docker/library/mariadb`, `quay.io/prometheus/mysqld-exporter` |

`public.ecr.aws/docker/library` is where AWS publishes Docker's official images. All images are available for amd64 and arm64.

## Install

You need a cluster with KubeBlocks 1.0. We test with 1.0.2.

```sh
helm install kubenice-mariadb oci://ghcr.io/kubenice/charts/kubenice-mariadb \
  --version 1.1.1 --namespace kb-system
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

## Update and remove

`helm upgrade` to a newer chart doesn't restart your databases. Each one stays on the definition it was created with, so the old definitions remain in the cluster after an update.

Upgrade a database like this, also to move it to the new chart. It restarts once:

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
cosign verify ghcr.io/kubenice/charts/kubenice-mariadb:1.1.1 \
  --certificate-identity https://github.com/kubenice/addons/.github/workflows/ci.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) explains how to add an engine or a version. The charts are licensed under [Apache-2.0](LICENSE).
