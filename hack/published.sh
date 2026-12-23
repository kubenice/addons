#!/usr/bin/env bash
# What anyone can pull from the registry:
#   hack/published.sh <chart>             lists the published versions, oldest first
#   hack/published.sh <chart> <version>   prints 200 or 404
set -euo pipefail
repository="kubenice/charts/$1"
answer="$(curl -sS --retry 3 -w '\n%{http_code}' "https://ghcr.io/token?scope=repository:$repository:pull")"
case "${answer##*$'\n'}" in
  200) token="$(jq -r .token <<<"${answer%$'\n'*}")" ;;
  401 | 403) # the package does not exist or is private
    [[ $# -eq 1 ]] || echo 404
    exit ;;
  *) echo "ghcr.io did not say whether $1 is published: $answer" >&2; exit 1 ;;
esac
get() { curl -sS --retry 3 -H "Authorization: Bearer $token" -H 'Accept: application/vnd.oci.image.manifest.v1+json' "$@"; }
if [[ $# -eq 1 ]]; then
  get --fail "https://ghcr.io/v2/$repository/tags/list?n=1000" | jq -r '.tags[] | select(test("^[0-9.]+$"))' | sort
else
  get -o /dev/null -w '%{http_code}\n' "https://ghcr.io/v2/$repository/manifests/$2"
fi
