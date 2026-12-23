#!/bin/bash
# Prints the role of this node. All nodes take writes, but applications use one of them, so that two transactions
# on the same rows meet in one server. Galera replicates the list of the nodes that were made primary, so all
# nodes agree: it is the last one on the list that is still in the cluster. Nothing on the list ever changes, so
# replaying the binary logs of another cluster can't get in its way.
set -euo pipefail
sql() {
  MYSQL_PWD="$MARIADB_ROOT_PASSWORD" mariadb --host=127.0.0.1 --user=root --skip-ssl --connect-timeout=3 \
    --batch --skip-column-names -e "$1"
}

ready="$(sql "SELECT GROUP_CONCAT(VARIABLE_VALUE ORDER BY VARIABLE_NAME) FROM information_schema.GLOBAL_STATUS
  WHERE VARIABLE_NAME IN ('WSREP_CLUSTER_STATUS', 'WSREP_READY')")"
[[ "$ready" == Primary,ON ]] || { echo secondary; exit; }

last() { sql "SELECT node FROM mysql.kubenice_primary $1 ORDER BY number DESC, id DESC LIMIT 1"; }
primary() { last "WHERE node IN (SELECT node_name FROM mysql.wsrep_cluster_members)"; }
me="$(hostname)"
# It also fails when the server is busy, so the answer after it counts.
primary="$(primary 2>/dev/null)" || {
  sql "CREATE TABLE IF NOT EXISTS mysql.kubenice_primary (id UUID PRIMARY KEY, number INT NOT NULL, node VARCHAR(255) NOT NULL) ENGINE=InnoDB"
  primary="$(primary)"
}
# The one before has left. Whoever takes over goes to the end of the list, or the other would get it back.
if [[ -z "$primary" || ("$primary" == "$me" && "$(last "")" != "$me") ]]; then
  number="$(sql "SELECT COALESCE(MAX(number), 0) + 1 FROM mysql.kubenice_primary")"
  sql "INSERT INTO mysql.kubenice_primary VALUES (UUID(), $number, '$me')"
  primary="$(primary)"
fi
[[ "$primary" == "$me" ]] && echo primary || echo secondary
