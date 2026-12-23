#!/usr/bin/env bash
# Pushes and signs every chart version that is not published yet. Run by CI on main, after hack/check.sh.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

for chart in charts/*/; do
  name="$(yq .name "$chart/Chart.yaml")"
  version="$(yq .version "$chart/Chart.yaml")"
  case "$(hack/published.sh "$name" "$version")" in
    200) echo "$name $version is published already"; continue ;;
    404) ;;
    *) echo "ghcr.io did not say whether $name $version is published" >&2; exit 1 ;;
  esac
  helm package "$chart" --destination "$out"
  # Helm writes the digest to stderr.
  pushed="$(helm push "$out/$name-$version.tgz" oci://ghcr.io/kubenice/charts 2>&1)" || { echo "$pushed" >&2; exit 1; }
  echo "$pushed"
  cosign sign --yes "ghcr.io/kubenice/charts/$name@$(awk '$1 == "Digest:" { print $2 }' <<<"$pushed")"
  [[ "$(hack/published.sh "$name" "$version")" == 200 ]] || {
    echo "$name $version is pushed, but the package is private. An owner has to make it public:" \
      "https://github.com/orgs/kubenice/packages/container/charts%2F$name/settings" >&2
    exit 1
  }
done
