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

# images prints the images a chart runs: those of its releases, and those of its backup and restore jobs with
# every value that the backup methods give to the variable in the tag.
images() {
  jq -r '. as $all
    | [(.[] | select(.kind == "ComponentVersion") | .spec.releases[].images[]),
       (.[] | select(.kind == "ActionSet") | .metadata.name as $set | .. | .image? // empty | strings | . as $image
         | [$all[] | select(.kind == "BackupPolicyTemplate") | .spec.backupMethods[] | select(.actionSetName == $set)
             | .env[]? | "$(\(.name))" as $variable | select($image | contains($variable))
             | (.value // .valueFrom.versionMapping[].mappedValue) as $value | $image | split($variable) | join($value)]
         | if length > 0 then .[] else $image end)]
    | unique[]'
}

# manifest IMAGE prints the list of platforms of an image. AWS stops sending data to an address that got 500 GB
# from it in a month without signing in, and GitHub's runners share theirs. It still tells the digest then, and
# Docker Hub has the official images under the same one.
manifest() {
  docker buildx imagetools inspect --raw "$1" 2>"$work/refused" && return
  local repository="${1#public.ecr.aws/}" token digest
  [[ "$repository" == docker/library/* ]] || { cat "$work/refused" >&2; return 1; }
  repository="${repository%:*}"
  token="$(curl -fsS "https://public.ecr.aws/token/?service=public.ecr.aws&scope=repository:$repository:pull" | jq -r .token)"
  digest="$(curl -fsSI -H "Authorization: Bearer $token" -H 'Accept: application/vnd.oci.image.index.v1+json' \
    "https://public.ecr.aws/v2/$repository/manifests/${1##*:}" | tr -d '\r' | awk 'tolower($1) == "docker-content-digest:" {print $2}')"
  [[ -n "$digest" ]] && docker buildx imagetools inspect --raw "docker.io/${repository#docker/}@$digest"
}

# promises prints what running databases look up in the objects that all chart versions share.
promises() {
  jq -r '.[] | (select(.kind == "ComponentVersion") | .spec.releases[] | "version \(.serviceVersion)"),
    (select(.kind == "ClusterDefinition") | .spec.topologies[] | .name as $topology | "topology \($topology)",
      ((.components[]?, .shardings[]?) | "component \(.name) of topology \($topology)"))' | sort -u
}

if [[ $# -eq 0 ]]; then cd charts; set -- *; cd ..; fi
for addon in "$@"; do
  echo "== $addon"
  chart="charts/$addon"
  name="$(yq .name "$chart/Chart.yaml")"
  version="$(yq .version "$chart/Chart.yaml")"
  objects="$work/$addon.json"
  helm lint --strict --quiet "$chart" || fail "helm lint"
  render "$chart" >"$objects"
  images <"$objects" >"$work/images"

  [[ "$name" == "kubenice-$addon" ]] || fail "the chart is called $name, want kubenice-$addon"
  # KubeBlocks sorts the definitions of an engine as text and takes the last one.
  [[ "$version" =~ ^[0-9]\.[0-9]\.[0-9]$ ]] || fail "chart version $version: every part must be one digit"

  jq -r --arg name "$name" --arg version "$version" --arg sources "$sources" --rawfile images "$work/images" '
    # KubeBlocks takes the text as a name, as the start of a name or as a pattern.
    def names($text): . == $text or startswith($text) or test($text);
    ([.[] | select(.kind == "ComponentVersion") | .spec.releases[].serviceVersion]) as $versions
    | ([.[] | select(.kind == "ComponentDefinition") | .metadata.name]) as $definitions
    | ([.[] | select(.kind == "ActionSet" and .spec.backupType == "Continuous") | .metadata.name]) as $logs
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
        (select(.kind == "BackupPolicyTemplate") | .spec.backupMethods[] | "\($id): method \(.name)" as $method
          | (([.env[]?.valueFrom.versionMapping[]?.serviceVersions[]?]) as $mapped | select($mapped | length > 0)
              | $versions - $mapped | .[] | "\($method) maps no image for \(.), so its backups never finish"),
            (select((.actionSetName | IN($logs[])) and (.targetVolumes | not))
              | "\($method) has no targetVolumes, so KubeBlocks leaves out the full backup and restores the logs into an empty database")),
        (select(.kind == "ClusterDefinition") | .spec.topologies[] | .name as $topology | (.components[]?, .shardings[]?) | .compDef // empty | . as $text
          | [$definitions[] | select(names($text))] | select(length != 1)
          | "\($id): \($text) of topology \($topology) is for \(length) definitions of this chart, want one"),
        (select(.kind == "ComponentVersion") | [.spec.compatibilityRules[].compDefs[]] as $texts
          | $definitions[] | select(any(names($texts[]); .) | not) | "\($id): no rule is for \(.), so it has no version to run")),
      ($images | split("\n")[] | select(. != "")
        | (select(test($sources) | not) | "\(.): not from an allowed registry"),
          (select(test("@")) | "\(.): KubeBlocks 1.0 never counts a pod as running when its image has a digest"),
          (select(test(":v?[0-9]+\\.[0-9]+\\.[0-9]+") | not) | "\(.): the tag is not a full version"))
  ' "$objects" >"$work/problems"
  while IFS= read -r problem; do fail "$problem"; done <"$work/problems"

  for image in $(<"$work/images"); do
    list=""
    # AWS answers 429 to more than a few requests in a row.
    for wait in 3 10 20 0; do
      list="$(manifest "$image")" && break
      sleep "$wait"
    done
    platforms="$(jq -r '[.manifests[]?.platform | "\(.os)/\(.architecture)"] | unique | join(" ")' <<<"$list")"
    for platform in linux/amd64 linux/arm64; do
      [[ " $platforms " == *" $platform "* ]] || fail "$image: no $platform image in the registry"
    done
  done

  last="$(hack/published.sh "$name" | tail -n 1)"
  if [[ -n "$last" ]]; then
    helm pull "oci://ghcr.io/kubenice/charts/$name" --version "$last" --untar --untardir "$work/$addon-last" >/dev/null 2>&1
    render "$work/$addon-last/$name" | promises >"$work/before"
    promises <"$objects" >"$work/now"
    comm -23 "$work/before" "$work/now" >"$work/gone"
    while IFS= read -r gone; do fail "$gone is in $last but not here, which breaks the databases that use it"; done <"$work/gone"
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
