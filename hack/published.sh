#!/usr/bin/env bash
# What anyone can pull from the registry:
#   hack/published.sh <chart>             lists the published versions, oldest first
#   hack/published.sh <chart> <version>   prints 200 or 404
set -euo pipefail
repository="kubenice/charts/$1"
# GHCR gives no token for a package that does not exist or is private.
token="$(curl -sS --retry 3 "https://ghcr.io/token?scope=repository:$repository:pull" | jq -r '.token // empty')"
get() { curl -sS --retry 3 -H "Authorization: Bearer $token" -H 'Accept: application/vnd.oci.image.manifest.v1+json' "$@"; }
if [[ $# -eq 1 ]]; then
  [[ -z "$token" ]] || get "https://ghcr.io/v2/$repository/tags/list?n=1000" | jq -r '.tags[] | select(test("^[0-9.]+$"))' | sort
elif [[ -z "$token" ]]; then
  echo 404
else
  get -o /dev/null -w '%{http_code}\n' "https://ghcr.io/v2/$repository/manifests/$2"
fi
