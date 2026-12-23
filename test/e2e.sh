#!/usr/bin/env bash
# Checks one addon in a throwaway k3d cluster with KubeBlocks and an S3 server for the backups. The checks
# here are what KubeNice does to a database of any engine; test/<addon>.sh says how to talk to this one.
#
#   test/e2e.sh mariadb            one-node databases and, when the engine has them, databases of several nodes
#   test/e2e.sh mariadb single     only the first
#   test/e2e.sh mariadb cluster    only the second
#   HOLD=1 test/e2e.sh mariadb     on a failure, keep the cluster until interrupted
#
# Needs docker, k3d, helm, jq, yq and curl, and about 4 GB of memory for each of the two.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export PATH="$PWD/bin:$PATH"

addon="${1:?usage: test/e2e.sh <addon> [single|cluster]}"
parts="${2:-single cluster}"
[[ -f "test/$addon.sh" ]] || { echo "no test/$addon.sh" >&2; exit 2; }
KUBEBLOCKS_VERSION="${KUBEBLOCKS_VERSION:-1.0.2}"
SNAPSHOTTER_VERSION=v8.2.0
cluster="addons-$addon-$$"
work="$(mktemp -d)"
export KUBECONFIG="$work/kubeconfig"
interrupted=""

chart="charts/$addon"
release="kubenice-$addon"
version="$(yq .version "$chart/Chart.yaml")"
read -ra versions <<<"$(yq '.versions | join(" ")' "$chart/values.yaml")" # newest first
topology="" component="$addon" account=root backup="" param="" param_value="" client_image=""
log_backup="" cluster_topology="" cluster_replicas=3 cluster_change=2
# shellcheck source=/dev/null
source "test/$addon.sh"
if [[ "$parts" == cluster && -z "$cluster_topology" ]]; then echo "$addon has no databases of several nodes"; exit; fi

node() { docker exec -i "k3d-$cluster-server-0" "$@"; }
kubectl() { node kubectl "$@"; }

cleanup() {
  status=$?
  trap - EXIT
  trap 'interrupted=1' INT TERM # an exit here would leave the cluster behind
  jobs -p | xargs kill 2>/dev/null || true
  if [[ $status -ne 0 ]]; then
    kubectl get clusters.apps.kubeblocks.io,componentversions,pods,backups.dataprotection.kubeblocks.io,opsrequests -A 2>/dev/null | grep -v kube-system >&2 || true
    kubectl -n lab get pods --field-selector status.phase=Failed -o name 2>/dev/null | while read -r pod; do
      echo "-- $pod"
      kubectl -n lab logs "$pod" --all-containers --tail=15 </dev/null
    done >&2 || true
    kubectl -n lab get pods -o json 2>/dev/null | jq -r '.items[] | .metadata.name as $pod | .status.containerStatuses[]? | select(.restartCount > 0) | "\($pod) \(.name)"' |
      while read -r pod container; do
        echo "-- $pod $container before its last restart"
        kubectl -n lab logs "$pod" -c "$container" --previous --tail=80 </dev/null
      done >&2 || true
    kubectl -n lab get events --field-selector type=Warning --sort-by=.lastTimestamp 2>/dev/null | tail -n 15 >&2 || true
    if [[ -n "${HOLD:-}" && -z "$interrupted" ]]; then
      echo "failed; $cluster is kept until interrupted" >&2
      while [[ -z "$interrupted" ]]; do sleep 2; done
    fi
  fi
  k3d cluster delete "$cluster" >/dev/null 2>&1 || true
  rm -rf "$work"
  exit "$status"
}
trap cleanup EXIT
trap 'interrupted=1; exit 130' INT TERM

expect() { [[ "$2" == "$3" ]] || { echo "$1: got \"$2\", want \"$3\"" >&2; return 1; }; echo "  ok: $1"; }

# wait_for SECONDS WANT COMMAND... polls until the command prints WANT, and gives up early on Failed.
wait_for() {
  local limit=$((SECONDS + $1)) want="$2" got=""
  shift 2
  while ((SECONDS < limit)); do
    got="$("$@" 2>/dev/null || true)"
    [[ "$got" == "$want" ]] && return
    [[ "$got" == Failed ]] && break
    sleep 2
  done
  echo "gave up waiting for \"$want\" from: $* (last: \"$got\")" >&2
  return 1
}

# status KIND NAME prints the phase of an object in the test's namespace.
status() { kubectl -n lab get "$1" "$2" -o 'jsonpath={.status.phase}'; }
running() { wait_for 420 Running status clusters.apps.kubeblocks.io "$1"; }

# back DATABASE waits until a database with data runs again and answers. After a restart in place, KubeBlocks
# calls it Running some seconds before the server takes connections.
back() { running "$1" && wait_for 60 42 get "$1"; }

# declare_database DATABASE VERSION [MORE] asks for a database small enough for the one node. MORE is JSON that is
# added to its component, such as the number of replicas; a database with several is one of the cluster topology.
declare_database() {
  local more="${3:-"{\"replicas\": 1}"}" topology="$topology"
  (($(jq .replicas <<<"$more") == 1)) || topology="$cluster_topology"
  kubectl apply -f - >/dev/null <<YAML
apiVersion: apps.kubeblocks.io/v1
kind: Cluster
metadata: {name: $1, namespace: lab}
spec:
  clusterDef: $release
  topology: $topology
  terminationPolicy: WipeOut
  componentSpecs:
    - name: $component
      serviceVersion: "$2"
      <<: $more
      resources:
        requests: {cpu: 50m, memory: 256Mi}
        limits: {cpu: 500m, memory: 512Mi}
      volumeClaimTemplates:
        - name: data
          spec: {storageClassName: expandable, accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Gi}}}
YAML
}
create() { declare_database "$@" && running "$1"; }

# operate DATABASE NAME SPEC runs an OpsRequest and waits for the database. SPEC is the JSON of the spec
# without the name of the database.
operate() {
  jq -n --arg database "$1" --arg name "$1-$2" --argjson spec "$3" '{apiVersion: "operations.kubeblocks.io/v1alpha1", kind: "OpsRequest",
    metadata: {name: $name, namespace: "lab"}, spec: ({clusterName: $database} + $spec)}' | kubectl apply -f - >/dev/null
  wait_for 420 Succeed status opsrequests "$1-$2"
  [[ "$3" == *'"Stop"'* ]] || back "$1"
}
# on_component FIELD TYPE JSON prints the spec of an operation on the one component.
on_component() { jq -nc --arg field "$1" --arg type "$2" --arg c "$component" --argjson more "$3" '{type: $type, ($field): [{componentName: $c} + $more]}'; }

set_param() { operate "$1" "$2" "$(on_component reconfigures Reconfiguring "{\"parameters\": [{\"key\": \"$param\", \"value\": \"$param_value\"}]}")"; }

# upgrade DATABASE VERSION also moves the database to the definition of the installed chart: that is what the
# empty name stands for. The backup method of an older definition doesn't know a version that is new in the chart.
upgrade() {
  operate "$1" "to-${2//./-}" "$(jq -nc --arg c "$component" --arg v "$2" \
    '{type: "Upgrade", upgrade: {components: [{componentName: $c, serviceVersion: $v, componentDefinitionName: ""}]}}')"
}

# password DATABASE prints the one of the administrator.
password() { kubectl -n lab get secret "$1-$component-account-$account" -o 'jsonpath={.data.password}' | base64 -d; }

# back_up DATABASE BACKUP
back_up() {
  kubectl apply -f - >/dev/null <<YAML
apiVersion: dataprotection.kubeblocks.io/v1alpha1
kind: Backup
metadata: {name: $2, namespace: lab}
spec: {backupPolicyName: $1-$component-backup-policy, backupMethod: $backup, deletionPolicy: Delete}
YAML
  wait_for 240 Completed status backups.dataprotection.kubeblocks.io "$2"
}

# backups_of DATABASE counts those that are done.
backups_of() {
  kubectl -n lab get backups.dataprotection.kubeblocks.io -o json |
    jq --arg policy "$1-$component-backup-policy" '[.items[] | select(.spec.backupPolicyName == $policy and .status.phase == "Completed")] | length'
}

# restore BACKUP DATABASE [TIME] restores into a new database. KubeBlocks calls it Running, and the operation a success,
# before the logs are replayed, and also when that fails.
restore() {
  operate "$2" restore "$(jq -nc --arg backup "$1" --arg time "${3:-}" '{type: "Restore", restore: ({backupName: $backup,
    backupNamespace: "lab", volumeRestorePolicy: "Parallel"} + if $time == "" then {} else {restorePointInTime: $time} end)}')"
  wait_for 120 true kubectl -n lab get component "$2-$component" -o 'jsonpath={.metadata.annotations.kubeblocks\.io/restore-done}'
}

# keep_logs DATABASE copies its logs to the backup repository from now on, and copied_until prints until when.
keep_logs() {
  kubectl -n lab patch clusters.apps.kubeblocks.io "$1" --type merge -p "{\"spec\": {\"backup\": {\"enabled\": false, \"method\": \"$backup\",
    \"pitrEnabled\": true, \"continuousMethod\": \"$log_backup\", \"retentionPeriod\": \"1d\"}}}" >/dev/null
}
log_copy() {
  kubectl -n lab get backups.dataprotection.kubeblocks.io -o json | jq -r --arg policy "$1-$component-backup-policy" --arg method "$log_backup" \
    ".items[] | select(.spec.backupPolicyName == \$policy and .spec.backupMethod == \$method) | $2"
}
copied_after() { [[ "$(log_copy "$1" '.status.timeRange.end // ""')" > "$2" ]] && echo yes; }

# to_the_second DATABASE NEW restores it as it was just before its data was deleted.
to_the_second() {
  local moment
  back_up "$1" "$1-full"
  sleep 2
  put_more "$1"
  sleep 2
  moment="$(date -u +%FT%TZ)"
  sleep 2
  drop "$1"
  wait_for 240 yes copied_after "$1" "$moment"
  restore "$(log_copy "$1" .metadata.name)" "$2" "$moment"
  expect "$2 is $1 as it was a second before its data was deleted" "$(get "$2") $(get_more "$2")" "42 43"
}

pod() { kubectl -n lab get pod "$1-$component-0" -o "jsonpath=$2"; }
instance() { pod "$1" '{.metadata.uid} {.status.containerStatuses[*].restartCount}'; }
definition() { kubectl -n lab get component "$1-$component" -o 'jsonpath={.spec.compDef}'; }

echo "== cluster with KubeBlocks $KUBEBLOCKS_VERSION"
# AWS stops sending data to an address that got 500 GB from it in a month, and GitHub's runners share theirs.
# Docker Hub has the same images, and k3s still asks AWS when Docker Hub refuses.
cat >"$work/registries.yaml" <<'YAML'
mirrors:
  public.ecr.aws:
    endpoint: ["https://registry-1.docker.io"]
    rewrite: {"^docker/library/(.*)": "library/$1"}
YAML
# shellcheck disable=SC2086 # K3D_ARGS is a list
k3d cluster create "$cluster" --registry-config "$work/registries.yaml" --no-lb --wait --timeout 180s --env 'K3D_FIX_MOUNTS=1@server:*' \
  --kubeconfig-update-default=false --kubeconfig-switch-context=false \
  --k3s-arg '--disable=traefik@server:*' --k3s-arg '--disable=metrics-server@server:*' ${K3D_ARGS:-} >"$work/k3d.log" 2>&1 ||
  { cat "$work/k3d.log" >&2; exit 1; }
k3d kubeconfig get "$cluster" >"$KUBECONFIG"

crds="https://raw.githubusercontent.com/kubernetes-csi/external-snapshotter/$SNAPSHOTTER_VERSION/client/config/crd/snapshot.storage.k8s.io"
curl -fsSL --remote-name-all --create-dirs --output-dir "$work/crds" --parallel \
  "https://github.com/apecloud/kubeblocks/releases/download/v$KUBEBLOCKS_VERSION/kubeblocks_crds.yaml" \
  "${crds}_volumesnapshotclasses.yaml" "${crds}_volumesnapshotcontents.yaml" "${crds}_volumesnapshots.yaml"
for crd in "$work"/crds/*.yaml; do kubectl apply --server-side -f - <"$crd" >/dev/null; done

kubectl create namespace lab >/dev/null
kubectl create namespace kb-system >/dev/null
wait_for 30 serviceaccount/default kubectl -n kb-system get serviceaccount default -o name
# Before the operator, so that the images are pulled at the same time.
kubectl apply -f - <test/csi-hostpath.yaml >/dev/null
kubectl apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: Pod
metadata: {name: s3, namespace: kb-system, labels: {app: s3}}
spec:
  containers:
    - name: s3
      image: docker.io/rustfs/rustfs:1.0.7
      env:
        - {name: RUSTFS_ACCESS_KEY, value: labaccess}
        - {name: RUSTFS_SECRET_KEY, value: labsecret123}
        - {name: RUSTFS_VOLUMES, value: /data}
      readinessProbe: {httpGet: {path: /health/ready, port: 9000}}
---
apiVersion: v1
kind: Service
metadata: {name: s3, namespace: kb-system}
spec: {selector: {app: s3}, ports: [{port: 9000}]}
---
apiVersion: v1
kind: Secret
metadata: {name: s3, namespace: kb-system}
stringData: {accessKeyId: labaccess, secretAccessKey: labsecret123}
YAML
# The chart's own registry is ApeCloud's in China. The limits leave room for the databases.
helm install kubeblocks kubeblocks --repo https://apecloud.github.io/helm-charts --version "$KUBEBLOCKS_VERSION" \
  --namespace kb-system --set 'autoInstalledAddons={}' --set image.registry=docker.io \
  --set resources.cpu=300m --set resources.memory=512Mi --wait --timeout 300s >/dev/null
kubectl -n kb-system wait --for=condition=Ready pod/s3 --timeout=180s >/dev/null
kubectl apply -f - >/dev/null <<'YAML'
apiVersion: dataprotection.kubeblocks.io/v1alpha1
kind: BackupRepo
metadata: {name: lab, annotations: {dataprotection.kubeblocks.io/is-default-repo: "true"}}
spec:
  storageProviderRef: minio
  accessMethod: Tool
  pvReclaimPolicy: Retain
  config: {bucket: lab, endpoint: "http://s3.kb-system.svc.cluster.local:9000"}
  credential: {name: s3, namespace: kb-system}
YAML

# KubeBlocks deletes a job with its log as soon as it is done. A second link to the file keeps the log.
docker exec "k3d-$cluster-server-0" sh -c \
  'mkdir /var/log/kept; while sleep 0.5; do cp -rl /var/log/pods/lab_* /var/log/kept/ 2>/dev/null; done' &

# Queries come from a pod of their own, which is there whatever happens to a database.
kubectl -n lab run client --image="$client_image" --restart=Never --command -- sleep infinity >/dev/null

echo "== the chart before $version"
old_version="$(hack/published.sh "$release" | awk -v v="$version" '$1 < v' | tail -n 1)"
if [[ -n "$old_version" ]]; then
  helm pull "oci://ghcr.io/kubenice/charts/$release" --version "$old_version" --untar --untardir "$work/old" >/dev/null 2>&1
else
  # A new addon is updated from itself, without its newest version.
  old_version=0.0.9
  mkdir "$work/old"
  cp -R "$chart" "$work/old/$release"
  yq -i ".version = \"$old_version\"" "$work/old/$release/Chart.yaml"
  yq -i 'del(.versions | select(length > 1) | .[0])' "$work/old/$release/values.yaml"
fi
installed() { wait_for 60 Available kubectl get componentdefinitions "$release-$1" -o 'jsonpath={.status.phase}'; }
helm install "$release" "$work/old/$release" --namespace kb-system >/dev/null
installed "$old_version"
kubectl -n lab wait --for=condition=Ready pod/client --timeout=180s >/dev/null
wait_for 120 Ready kubectl get backuprepos lab -o 'jsonpath={.status.phase}'
if [[ " $parts " == *" single "* ]]; then
  create old "$(yq '.versions[1] // .versions[0]' "$work/old/$release/values.yaml")"
  put old
  set_param old param
  back_up old old-1
  echo "  ok: a database runs on chart $old_version"
  before="$(instance old)"
fi

echo "== chart $version"
helm upgrade "$release" "$chart" --namespace kb-system >/dev/null
installed "$version"
if [[ " $parts " == *" single "* ]]; then
  # KubeBlocks goes through all databases again when it starts, as after a reboot of its node.
  kubectl -n kb-system rollout restart deployment kubeblocks >/dev/null
  kubectl -n kb-system rollout status deployment kubeblocks --timeout=120s >/dev/null
  sleep 30 # to take over from the operator before, and to act on the change if it would
  expect "the update leaves a running database alone" "$(instance old)" "$before"
fi

# updated goes on with the database of the older chart.
updated() {
  operate old restart "$(on_component restart Restart '{}')"
  expect "it restarts on its old definition" "$(definition old) $(get old)" "$release-$old_version 42"
  back_up old old-2
  echo "  ok: it is backed up"
  upgrade old "${versions[0]}"
  expect "an upgrade moves it to the new definition" "$(definition old) $(version_of old)" "$release-$version ${versions[0]}"
  expect "its data is there" "$(get old)" 42
  expect "its $param is still changed" "$(param_now old)" "$param_value"
  back_up old old-3
  echo "  ok: it is backed up after the upgrade"
  restore old-1 old-copy
  expect "a backup made with chart $old_version restores" "$(get old-copy)" 42
}

# operations does what the console offers for a running database.
operations() {
  create a "${versions[0]}"
  put a
  expect "a new database runs ${versions[0]}" "$(definition a) $(version_of a)" "$release-$version ${versions[0]}"
  expect "a value written is read back" "$(get a)" 42
  check a

  back_up a a-1
  restore a-1 b
  expect "a backup restores into a new database" "$(get b)" 42
  kubectl -n lab delete clusters.apps.kubeblocks.io b --wait=false >/dev/null

  operate a scale "$(on_component verticalScaling VerticalScaling '{"requests": {"cpu": "50m", "memory": "256Mi"}, "limits": {"cpu": "1", "memory": "1Gi"}}')"
  expect "it has more memory" "$(pod a '{.spec.containers[0].resources.limits.memory}') $(get a)" "1Gi 42"
  scaled a
  operate a grow "$(on_component volumeExpansion VolumeExpansion '{"volumeClaimTemplates": [{"name": "data", "storage": "2Gi"}]}')"
  expect "its volume has grown" "$(kubectl -n lab get pvc "data-a-$component-0" -o 'jsonpath={.status.capacity.storage}')" 2Gi

  set_param a param
  expect "$param is changed" "$(param_now a)" "$param_value"
  operate a stop '{"type": "Stop"}'
  wait_for 60 Stopped status clusters.apps.kubeblocks.io a
  operate a start '{"type": "Start"}'
  expect "data and $param survive a stop" "$(get a) $(param_now a)" "42 $param_value"
  killed "a-$component-0"
  wait_for 60 42 get a
  echo "  ok: data survives a crash of the server"
  kubectl -n lab delete pod "a-$component-0" --grace-period=0 --force >/dev/null 2>&1
  wait_for 60 Updating status clusters.apps.kubeblocks.io a || true # it may be back already
  back a
  echo "  ok: data survives the loss of the pod"

  operate a expose "$(on_component expose Expose '{"switch": "Enable", "services": [{"name": "nodeport", "serviceType": "NodePort"}]}')"
  local node port
  node="$(kubectl get nodes -o 'jsonpath={.items[0].status.addresses[?(@.type=="InternalIP")].address}')"
  port="$(kubectl -n lab get services -l app.kubernetes.io/instance=a -o json | jq -r '[.items[].spec | select(.type == "NodePort") | .ports[0].nodePort][0]')"
  wait_for 30 42 get a "$node" "$port"
  echo "  ok: it answers on a node port"
}

# early stops a database while it is being created. A start script that is process 1 loses the signal, and the pod
# hangs until its grace period is over. KubeBlocks does this to a running database too: a change of memory also
# changes the configuration, so it may stop a pod that it has just started.
early() {
  declare_database d "${versions[0]}"
  node timeout 180 sh -c "until crictl ps -q --label io.kubernetes.pod.name=d-$component-0 | grep -q .; do sleep 0.2; done"
  kubectl -n lab delete pod "d-$component-0" --timeout=90s >/dev/null ||
    { echo "a pod that is told to stop while its server starts doesn't stop" >&2; return 1; }
  running d
  put d
  expect "a database that was stopped while it was created works" "$(get d)" 42
}

# upgrades takes a database from the oldest version to the newest, one step at a time.
upgrades() {
  local i last=$((${#versions[@]} - 1))
  create c "${versions[last]}"
  put c
  back_up c c-0
  for ((i = last - 1; i >= 0; i--)); do
    upgrade c "${versions[i]}"
    expect "an upgrade to ${versions[i]} keeps the data" "$(version_of c) $(get c)" "${versions[i]} 42"
    # The backup tool has to follow the server to the new version.
    back_up c "c-$((last - i))"
    echo "  ok: ${versions[i]} is backed up"
  done
  kubectl -n lab patch clusters.apps.kubeblocks.io c --type merge -p \
    "{\"spec\": {\"backup\": {\"enabled\": true, \"method\": \"$backup\", \"cronExpression\": \"* * * * *\", \"retentionPeriod\": \"1d\"}}}" >/dev/null
  wait_for 180 $((last + 2)) backups_of c
  echo "  ok: a scheduled backup runs"
}

# rewound restores a database of one node to a point in time.
rewound() {
  create p "${versions[0]}"
  keep_logs p
  put p
  to_the_second p p-copy
}

# primaries DATABASE prints the nodes that KubeBlocks sends the applications to; there must be exactly one.
primaries() { kubectl -n lab get pods -l "app.kubernetes.io/instance=$1,kubeblocks.io/role=primary" -o 'jsonpath={.items[*].metadata.name}'; }
primary_is_not() { local now; now="$(primaries "$1")"; [[ -n "$now" && "$now" != *" "* && "$now" != "$2" ]] && echo yes; }
nodes() { kubectl -n lab get pods -l "app.kubernetes.io/instance=$1,apps.kubeblocks.io/component-name=$component" -o json |
  jq -r '.items[] | select(any(.status.conditions[]?; .type == "Ready" and .status == "True")) | .metadata.name' | sort | xargs; }
# everywhere DATABASE prints the value as each of its nodes has it.
everywhere() { local node; for node in $(nodes "$1"); do get "$1" "$node.$1-$component-headless"; done | xargs; }
times() { local all=""; for ((i = 0; i < $2; i++)); do all+=" $1"; done; echo "${all# }"; }

# writes DATABASE writes numbers until it is stopped, and notes those that the database confirmed.
writes() {
  local n=0
  while :; do
    n=$((n + 1))
    if write "$1" "$n" >/dev/null 2>&1; then echo "$n $(date +%s)" >>"$work/$1.confirmed"; fi
    sleep 0.3
  done
}
# through SECONDS WHAT COMMAND... runs the command while the numbers are written, and tells how long they stopped.
through() {
  local limit="$1" what="$2" database="$3" start longest
  shift 3
  start="$(date +%s)"
  "$@"
  sleep 3
  longest="$(awk -v start="$start" '$2 >= start { if ($2 - last > max && last) max = $2 - last } { last = $2 } END { print max + 0 }' "$work/$database.confirmed")"
  if ((longest > limit)); then echo "$what: no write for $longest s, want $limit at most" >&2; return 1; fi
  echo "  ok: $what; writes stopped for $longest s at most"
}
# kept DATABASE prints the confirmed numbers that the database doesn't have.
kept() { comm -23 <(cut -d ' ' -f 1 "$work/$1.confirmed" | sort) <(written "$1" | sort) | xargs; }

switched() { operate ha "$1" "$(on_component switchover Switchover "$2")"; wait_for 60 yes primary_is_not ha "$3"; }
# killed POD... ends the servers as a power cut does: at once, without a chance to write anything.
killed() {
  local pod pids=()
  for pod in "$@"; do
    # shellcheck disable=SC2016 # expanded in the node
    pids+=("$(node sh -c 'crictl inspect --output go-template --template "{{.info.pid}}" "$(crictl ps -q --name "^$1\$" --label "io.kubernetes.pod.name=$2")"' \
      sh "$(kubectl -n lab get pod "$pod" -o 'jsonpath={.spec.containers[0].name}')" "$pod")")
  done
  node kill -9 "${pids[@]}"
}
crashed() { kubectl -n lab delete pod "$1" --grace-period=0 --force >/dev/null 2>&1; wait_for 90 yes primary_is_not ha "$1"; }
has_nodes() { wait_for 420 "$2" eval "nodes $1 | wc -w | xargs"; }

# nodes_fail goes on with a database of several nodes when nodes go.
nodes_fail() {
  local first second all="$cluster_replicas" more=$((cluster_replicas + cluster_change))
  create ha "${versions[0]}" "{\"replicas\": $all, \"tls\": true, \"issuer\": {\"name\": \"KubeBlocks\"}}"
  put ha
  expect "all $all nodes have the data" "$(everywhere ha)" "$(times 42 "$all")"
  first="$(primaries ha)"
  expect "one of them is the primary" "$(wc -w <<<"$first" | xargs)" 1
  tls ha
  writes ha &
  local writer=$!
  sleep 3

  second="$(nodes ha | tr ' ' '\n' | grep -vx "$first" | tail -n 1)"
  through 10 "a switchover" ha switched to "{\"instanceName\": \"$first\", \"candidateName\": \"$second\"}" "$first"
  expect "the candidate is the primary" "$(primaries ha)" "$second"
  through 10 "a switchover to any node" ha switched any "{\"instanceName\": \"$second\"}" "$second"

  first="$(primaries ha)"
  through 40 "the loss of the primary" ha crashed "$first"
  has_nodes ha "$all"
  back ha
  echo "  ok: the lost node is back"

  through 10 "$cluster_change more nodes" ha operate ha out "$(on_component horizontalScaling HorizontalScaling "{\"scaleOut\": {\"replicaChanges\": $cluster_change}}")"
  has_nodes ha "$more"
  expect "all $more nodes have the data" "$(everywhere ha)" "$(times 42 "$more")"
  through 20 "$cluster_change nodes less" ha operate ha in "$(on_component horizontalScaling HorizontalScaling "{\"scaleIn\": {\"replicaChanges\": $cluster_change}}")"
  has_nodes ha "$all"
  through 20 "a restart of all nodes, one by one" ha operate ha restart "$(on_component restart Restart '{}')"
  through 20 "a changed $param" ha set_param ha param
  expect "$param is changed" "$(param_now ha)" "$param_value"

  first="$(nodes ha | tr ' ' '\n' | grep -vx "$(primaries ha)" | tail -n 1)"
  through 10 "a node rebuilt on an empty volume" ha operate ha rebuild "$(jq -nc --arg c "$component" --arg n "$first" \
    '{type: "RebuildInstance", force: true, rebuildFrom: [{componentName: $c, inPlace: true, instances: [{name: $n}]}]}')"
  has_nodes ha "$all"
  expect "all $all nodes have the data" "$(everywhere ha)" "$(times 42 "$all")"

  # shellcheck disable=SC2046 # a list of pods
  killed $(nodes ha)
  kubectl -n lab delete pods -l "app.kubernetes.io/instance=ha,apps.kubeblocks.io/component-name=$component" --grace-period=0 --force >/dev/null 2>&1
  has_nodes ha "$all"
  back ha
  echo "  ok: it comes back by itself after a power cut on all nodes"
  operate ha stop '{"type": "Stop"}'
  wait_for 90 Stopped status clusters.apps.kubeblocks.io ha
  operate ha start '{"type": "Start"}'
  has_nodes ha "$all"
  expect "all nodes have the data after a stop" "$(everywhere ha)" "$(times 42 "$all")"

  sleep 3
  kill "$writer"
  wait "$writer" 2>/dev/null || true
  expect "none of the $(wc -l <"$work/ha.confirmed" | xargs) confirmed writes is lost" "$(kept ha)" ""
}

# nodes_rewound restores a database of several nodes to a point in time, with a new primary after the backup.
nodes_rewound() {
  local first
  create hp "${versions[0]}" "{\"replicas\": $cluster_replicas}"
  keep_logs hp
  put hp
  first="$(primaries hp)"
  kubectl -n lab delete pod "$first" >/dev/null
  wait_for 90 yes primary_is_not hp "$first"
  back hp
  to_the_second hp hp-copy
  has_nodes hp-copy "$cluster_replicas"
  expect "all nodes of the copy have the data" "$(everywhere hp-copy)" "$(times 42 "$cluster_replicas")"
}

# nodes_upgraded takes a database of several nodes from the oldest version to the newest, one step at a time.
nodes_upgraded() {
  local last=$((${#versions[@]} - 1)) step
  create hu "${versions[last]}" "{\"replicas\": $cluster_replicas}"
  put hu
  writes hu &
  local writer=$!
  sleep 3
  for ((step = last - 1; step >= 0; step--)); do
    through 30 "an upgrade to ${versions[step]}, one node after another" hu upgrade hu "${versions[step]}"
    has_nodes hu "$cluster_replicas"
    expect "it runs ${versions[step]}" "$(version_of hu) $(everywhere hu)" "${versions[step]} $(times 42 "$cluster_replicas")"
    back_up hu "hu-$step"
    echo "  ok: ${versions[step]} is backed up"
  done
  kill "$writer"
  wait "$writer" 2>/dev/null || true
  expect "none of the $(wc -l <"$work/hu.confirmed" | xargs) confirmed writes is lost" "$(kept hu)" ""
}

# At the same time, to save time.
tracks=()
[[ " $parts " != *" single "* ]] || tracks+=(updated operations early upgrades ${log_backup:+rewound})
[[ " $parts " != *" cluster "* || -z "$cluster_topology" ]] || tracks+=(nodes_fail nodes_upgraded ${log_backup:+nodes_rewound})
pids=()
for track in "${tracks[@]}"; do
  "$track" >"$work/$track.log" 2>&1 &
  pids+=("$!")
done
failed=""
for i in "${!tracks[@]}"; do
  wait "${pids[i]}" || failed=1
  echo "-- ${tracks[i]}"
  cat "$work/${tracks[i]}.log"
done
[[ -z "$failed" ]] || exit 1

echo "== logs"
expect "the logs of backup and restore jobs were kept" "$(node sh -c 'ls /var/log/kept' | grep -cE '^lab_(dp-backup|restore)' | sed 's/^[1-9].*/some/')" some
secrets="$(kubectl -n lab get secrets -o name | grep -- -account-)" || { echo "no database has a password to look for" >&2; exit 1; }
for secret in $secrets; do
  expect "no log holds the password in $secret" \
    "$(kubectl -n lab get "$secret" -o 'jsonpath={.data.password}' | base64 -d | node grep -rlF -f - /var/log/kept || true)" ""
done
echo "== all checks passed"
