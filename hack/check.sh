#!/usr/bin/env bash
# Checks the charts without a cluster: hack/check.sh [addon...]
# Needs helm, jq, yq (github.com/mikefarah/yq), curl and docker buildx.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export PATH="$PWD/bin:$PATH"

# Docker's official images as AWS publishes them, and the registry of the Prometheus project.
sources='^(public\.ecr\.aws/docker/library|quay\.io/prometheus)/'

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failed=0
fail() { echo "  $addon: $*" >&2; failed=1; }

render() { helm template x "$1" --namespace kb-system | yq -o=json -I=0 'select(. != null)' | jq -s 'sort_by(.kind, .metadata.name)'; }

if [[ $# -eq 0 ]]; then cd charts; set -- *; cd ..; fi
for addon in "$@"; do
  echo "== $addon"
  chart="charts/$addon"
  name="$(yq .name "$chart/Chart.yaml")"
  version="$(yq .version "$chart/Chart.yaml")"
  objects="$work/$addon.json"
  helm lint --strict --quiet "$chart" || fail "helm lint"
  render "$chart" >"$objects"

  [[ "$name" == "kubenice-$addon" ]] || fail "the chart is called $name, want kubenice-$addon"
  # KubeBlocks sorts the definitions of an engine as text and takes the last one.
  [[ "$version" =~ ^[0-9]\.[0-9]\.[0-9]$ ]] || fail "chart version $version: every part must be one digit"

  while IFS= read -r problem; do fail "$problem"; done < <(jq -r --arg name "$name" --arg version "$version" --arg sources "$sources" '
    def images: [.. | .image? // empty | strings] | unique;
    ([.[] | select(.kind == "ComponentVersion") | .spec.releases[].images[]]) as $served
    | ([.[] | select(.kind == "BackupPolicyTemplate") | .. | .mappedValue? // empty]) as $tags
    | ([.[] | select(.kind == "BackupPolicyTemplate") | .. | .serviceVersions? // empty | .[]]) as $mapped
    | ([.[] | select(.kind == "ComponentDefinition") | .metadata.name]) as $definitions
    | (.[]
      | (.kind + " " + .metadata.name) as $id
      | (.kind == "ClusterDefinition" or .kind == "ComponentVersion") as $shared
      | (.metadata.name | endswith("-" + $version)) as $versioned
      | (select(.metadata.name | startswith($name) | not) | "\($id): the name must start with \($name)"),
        (select($shared and $versioned) | "\($id): every chart version shares this object, so its name has no version"),
        (select(($shared or $versioned) | not) | "\($id): the name must end with -\($version), or an update changes it under running databases"),
        (select($versioned and .metadata.annotations["helm.sh/resource-policy"] != "keep") | "\($id): no annotation helm.sh/resource-policy: keep, so an update deletes it under running databases"),
        (select((.apiVersion | startswith("apps.kubeblocks.io/")) and .metadata.annotations["kubeblocks.io/crd-api-version"] != .apiVersion) | "\($id): KubeBlocks ignores it without the annotation kubeblocks.io/crd-api-version"),
        (select($versioned) | .spec | (.compDefs[]?, .componentDef?) | strings
          | select(. as $def | $definitions | index($def) | not) | "\($id): is for \(.), want the name of a ComponentDefinition in this chart, or it also changes databases of other chart versions"),
        (select(.kind == "ComponentVersion" and ($mapped | length > 0)) | .spec.releases[].serviceVersion
          | select(. as $v | $mapped | index($v) | not) | "\($id): no backup method maps \(.), so its backups fail"),
        (select(.kind == "ActionSet") | images[] as $image | $tags[] as $tag
          | ($image | gsub("\\$\\(IMAGE_TAG\\)"; $tag)) as $job
          | select($served | index($job) | not) | "\($id): a job runs \($job), which no release has")),
      ($served | unique[]
        | (select(test($sources) | not) | "\(.): not from an allowed registry"),
          (select(test("@")) | "\(.): KubeBlocks 1.0 never counts a pod as running when its image has a digest"),
          (select(test(":v?[0-9]+\\.[0-9]+\\.[0-9]+") | not) | "\(.): the tag is not a full version"))
  ' "$objects")

  for image in $(jq -r '[.[] | select(.kind == "ComponentVersion") | .spec.releases[].images[]] | unique[]' "$objects"); do
    manifest=""
    # AWS answers 429 to more than a few requests in a row.
    for wait in 3 10 20 0; do
      manifest="$(docker buildx imagetools inspect --raw "$image")" && break
      sleep "$wait"
    done
    platforms="$(jq -r '[.manifests[]?.platform | "\(.os)/\(.architecture)"] | unique | join(" ")' <<<"$manifest")"
    for platform in linux/amd64 linux/arm64; do
      [[ " $platforms " == *" $platform "* ]] || fail "$image: no $platform image in the registry"
    done
  done

  last="$(hack/published.sh "$name" | tail -n 1)"
  if [[ -n "$last" ]]; then
    helm pull "oci://ghcr.io/kubenice/charts/$name" --version "$last" --untar --untardir "$work/$addon-last" >/dev/null 2>&1
    for gone in $(yq '.versions[]' "$work/$addon-last/$name/values.yaml"); do
      [[ " $(yq '.versions | join(" ")' "$chart/values.yaml") " == *" $gone "* ]] || fail "version $gone is in $last but not here, which breaks the databases that run it"
    done
  fi
  case "$(hack/published.sh "$name" "$version")" in
    404) echo "  $version is not published yet" ;;
    200)
      helm pull "oci://ghcr.io/kubenice/charts/$name" --version "$version" --untar --untardir "$work/$addon" >/dev/null
      diff <(render "$work/$addon/$name") "$objects" >&2 || fail "$version is published with other content; raise the chart version"
      ;;
    *) fail "ghcr.io did not say whether $version is published" ;;
  esac
done
[[ $failed -eq 0 ]] || exit 1
echo "== all charts are fine"
