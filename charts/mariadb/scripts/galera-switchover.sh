#!/bin/bash
# Makes another node the primary. KubeBlocks also calls this for every node that it is about to restart or remove.
set -euo pipefail
[[ "$KB_SWITCHOVER_ROLE" == primary ]] || exit 0
sql() {
  MYSQL_PWD="$MARIADB_ROOT_PASSWORD" mariadb --host=127.0.0.1 --user=root --skip-ssl --connect-timeout=3 \
    --batch --skip-column-names -e "$1"
}
# shellcheck disable=SC2016 # expanded by the other bash
state() { timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/4569" && cat <&3' sh "$1.${KB_SWITCHOVER_CURRENT_FQDN#*.}" 2>/dev/null || true; }

candidates="${KB_SWITCHOVER_CANDIDATE_NAME:-$(sql "SELECT node_name FROM mysql.wsrep_cluster_members
  WHERE node_name <> @@wsrep_node_name ORDER BY node_name")}"
for node in $candidates; do
  [[ "$(state "$node")" == primary ]] || { echo "$node is not ready" >&2; continue; }
  number="$(sql "SELECT MAX(number) + 1 FROM mysql.kubenice_primary")"
  sql "INSERT INTO mysql.kubenice_primary VALUES (UUID(), $number, '$node')"
  exit
done
echo "no other node can take over" >&2
exit 1
