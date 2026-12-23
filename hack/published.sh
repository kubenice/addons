#!/usr/bin/env bash
# Says whether anyone can pull a chart version: hack/published.sh <chart> <version> prints 200 or 404.
set -euo pipefail
# GHCR gives no token for a package that does not exist or is private.
token="$(curl -sS --retry 3 "https://ghcr.io/token?scope=repository:kubenice/charts/$1:pull" | jq -r '.token // empty')"
if [[ -z "$token" ]]; then echo 404; exit; fi
curl -sS --retry 3 -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $token" \
  -H 'Accept: application/vnd.oci.image.manifest.v1+json' "https://ghcr.io/v2/kubenice/charts/$1/manifests/$2"
