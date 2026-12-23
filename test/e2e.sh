#!/usr/bin/env bash
# Live check of one addon in a throwaway k3d cluster with KubeBlocks and an S3 server for the backups.
#
#   test/e2e.sh mariadb          runs test/mariadb.sh
#   HOLD=1 test/e2e.sh mariadb   on a failure, keep the cluster until interrupted
#
# Needs docker, k3d, helm, yq and curl, and about 3 GB of memory.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export PATH="$PWD/bin:$PATH"

addon="${1:?usage: test/e2e.sh <addon>}"
[[ -f "test/$addon.sh" ]] || { echo "no test/$addon.sh" >&2; exit 2; }
KUBEBLOCKS_VERSION="${KUBEBLOCKS_VERSION:-1.0.2}"
SNAPSHOTTER_VERSION=v8.2.0
cluster="addons-$addon-$$"
work="$(mktemp -d)"
export KUBECONFIG="$work/kubeconfig"
interrupted=""

kubectl() { docker exec -i "k3d-$cluster-server-0" kubectl "$@"; }

cleanup() {
  status=$?
  trap - EXIT
  trap 'interrupted=1' INT TERM # an exit here would leave the cluster behind
  jobs -p | xargs kill 2>/dev/null || true
  if [[ $status -ne 0 ]]; then
    kubectl get clusters.apps.kubeblocks.io,componentversions,pods,backups.dataprotection.kubeblocks.io,opsrequests -A 2>/dev/null | grep -v kube-system >&2 || true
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

# operate DATABASE NAME SPEC runs an OpsRequest, whose spec is given as JSON, and waits for the database.
operate() {
  kubectl apply -f - >/dev/null <<JSON
{"apiVersion": "operations.kubeblocks.io/v1alpha1", "kind": "OpsRequest", "metadata": {"name": "$2", "namespace": "lab"}, "spec": $3}
JSON
  wait_for 420 Succeed status opsrequests "$2"
  running "$1"
}

# back_up DATABASE COMPONENT METHOD NAME
back_up() {
  kubectl apply -f - >/dev/null <<YAML
apiVersion: dataprotection.kubeblocks.io/v1alpha1
kind: Backup
metadata: {name: $4, namespace: lab}
spec: {backupPolicyName: $1-$2-backup-policy, backupMethod: $3, deletionPolicy: Delete}
YAML
  wait_for 240 Completed status backups.dataprotection.kubeblocks.io "$4"
}

# restore BACKUP DATABASE restores into a new database.
restore() {
  operate "$2" "$2-restore" "{\"clusterName\": \"$2\", \"type\": \"Restore\", \"restore\": {\"backupName\": \"$1\", \"backupNamespace\": \"lab\", \"volumeRestorePolicy\": \"Parallel\"}}"
}

echo "== cluster with KubeBlocks $KUBEBLOCKS_VERSION"
# shellcheck disable=SC2086 # K3D_ARGS is a list
k3d cluster create "$cluster" --no-lb --wait --timeout 180s \
  --kubeconfig-update-default=false --kubeconfig-switch-context=false \
  --k3s-arg '--disable=traefik@server:*' --k3s-arg '--disable=metrics-server@server:*' ${K3D_ARGS:-} >"$work/k3d.log" 2>&1 ||
  { cat "$work/k3d.log" >&2; exit 1; }
k3d kubeconfig get "$cluster" >"$KUBECONFIG"

crds="https://raw.githubusercontent.com/kubernetes-csi/external-snapshotter/$SNAPSHOTTER_VERSION/client/config/crd/snapshot.storage.k8s.io"
curl -fsSL --remote-name-all --output-dir "$work" --parallel \
  "https://github.com/apecloud/kubeblocks/releases/download/v$KUBEBLOCKS_VERSION/kubeblocks_crds.yaml" \
  "${crds}_volumesnapshotclasses.yaml" "${crds}_volumesnapshotcontents.yaml" "${crds}_volumesnapshots.yaml"
for crd in "$work"/*.yaml; do kubectl apply --server-side -f - <"$crd" >/dev/null; done

kubectl create namespace lab >/dev/null
kubectl create namespace kb-system >/dev/null
wait_for 30 serviceaccount/default kubectl -n kb-system get serviceaccount default -o name
# Before the operator, so that both images are pulled at the same time.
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

echo "== $addon"
release="kubenice-$addon"
helm install "$release" "charts/$addon" --namespace kb-system >/dev/null
wait_for 60 Available kubectl get componentversions "$release" -o 'jsonpath={.status.phase}'
wait_for 120 Ready kubectl get backuprepos lab -o 'jsonpath={.status.phase}'
# shellcheck source=/dev/null
source "test/$addon.sh"
echo "== all checks passed"
