# shellcheck shell=bash disable=SC2154 # sourced by e2e.sh, which sets addon, release and work

# create DATABASE VERSION creates a database small enough for the one node.
create() {
  kubectl apply -f - >/dev/null <<YAML
apiVersion: apps.kubeblocks.io/v1
kind: Cluster
metadata: {name: $1, namespace: lab}
spec:
  clusterDef: kubenice-mariadb
  topology: standalone
  terminationPolicy: WipeOut
  componentSpecs:
    - name: mariadb
      serviceVersion: "$2"
      replicas: 1
      resources:
        requests: {cpu: 50m, memory: 256Mi}
        limits: {cpu: 500m, memory: 512Mi}
      volumeClaimTemplates:
        - name: data
          spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Gi}}}
YAML
  running "$1"
}

# query DATABASE SQL logs in through the Service.
query() {
  # shellcheck disable=SC2016 # expanded in the pod
  kubectl -n lab exec "$1-mariadb-0" -c mariadb -- sh -c \
    'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb --host="$1" --user=root --batch --skip-column-names -e "$2"' sh "$1-mariadb" "$2"
}
put() { query "$1" "CREATE DATABASE lab; CREATE TABLE lab.answers (id INT PRIMARY KEY, value INT) ENGINE=InnoDB; INSERT INTO lab.answers VALUES (1, 42)"; }
get() { query "$1" "SELECT value FROM lab.answers WHERE id = 1"; }
version_of() { query "$1" "SELECT SUBSTRING_INDEX(VERSION(), '-', 1)"; }
pod() { kubectl -n lab get pod "$1-mariadb-0" -o "jsonpath=$2"; }

# upgrades takes a database from the oldest version to the newest, one step at a time.
upgrades() {
  create old 10.11.20
  put old
  back_up old mariadb mariadb-backup old-0
  local version
  for version in 11.4.14 11.8.10; do
    operate old "old-${version//./-}" "{\"clusterName\": \"old\", \"type\": \"Upgrade\", \"upgrade\": {\"components\": [{\"componentName\": \"mariadb\", \"serviceVersion\": \"$version\"}]}}"
    expect "the upgraded server runs $version" "$(version_of old)" "$version"
    expect "the value survives the upgrade" "$(get old)" 42
    # The backup tool has to follow the server to the new version.
    back_up old mariadb mariadb-backup "old-${version//./-}"
    echo "  ok: $version is backed up"
  done
}

# Next to the checks of the other database, to save time.
upgrades >"$work/upgrades.log" 2>&1 &
upgrades_pid=$!

create a 11.8.10
put a
expect "the server runs 11.8.10" "$(version_of a)" 11.8.10
expect "a value written is read back" "$(get a)" 42
expect "the server's image is the one from AWS" "$(pod a '{.spec.containers[0].image}')" public.ecr.aws/docker/library/mariadb:11.8.10
expect "the buffer pool follows the memory limit" "$(query a 'SELECT @@GLOBAL.innodb_buffer_pool_size')" 268435456
expect "the exporter reports mysql_up" \
  "$(kubectl get --raw /api/v1/namespaces/lab/pods/a-mariadb-0:9104/proxy/metrics | awk '$1 == "mysql_up" { print $2 }')" 1

operate a a-parameter '{"clusterName": "a", "type": "Reconfiguring", "reconfigures": [{"componentName": "mariadb", "parameters": [{"key": "max_connections", "value": "300"}]}]}'
expect "a changed parameter reaches the server" "$(query a 'SELECT @@GLOBAL.max_connections')" 300

back_up a mariadb mariadb-backup a-1
restore a-1 b
expect "the backup restores into a new database" "$(get b)" 42
kubectl -n lab delete clusters.apps.kubeblocks.io b --wait=false >/dev/null

wait "$upgrades_pid" || { cat "$work/upgrades.log" >&2; exit 1; }
cat "$work/upgrades.log"

# An update of the chart brings new definitions and must leave the running databases alone.
before="$(pod a '{.metadata.uid} {.status.containerStatuses[*].restartCount}')"
cp -R "charts/$addon" "$work/next"
yq -i '.version = "9.9.9"' "$work/next/Chart.yaml"
helm upgrade "$release" "$work/next" --namespace kb-system >/dev/null
wait_for 60 Available kubectl get componentdefinitions kubenice-mariadb-9.9.9 -o 'jsonpath={.status.phase}'
sleep 20 # time for KubeBlocks to act on the change, if it would
expect "a chart update leaves a running database alone" "$(pod a '{.metadata.uid} {.status.containerStatuses[*].restartCount}')" "$before"
back_up a mariadb mariadb-backup a-2
echo "  ok: that database can still be backed up"
