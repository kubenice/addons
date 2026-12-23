#!/bin/bash
# Brings restored data forward to DP_RESTORE_TIME, with the binary logs that binlog-archive.sh copied.
set -euo pipefail
export PATH="$PATH:$DP_DATASAFED_BIN_PATH" TZ=UTC
work="$(umask 077; mktemp -d)"
trap 'rm -rf "$work"' EXIT

quoted() { printf '%s' "$1" | sed 's/[\\"]/\\&/g; s/^/"/; s/$/"/'; }
cat >"$work/client.cnf" <<CNF
[client]
host=$(quoted "$DP_DB_HOST")
port=$DP_DB_PORT
user=$(quoted "$DP_DB_USER")
password=$(quoted "$DP_DB_PASSWORD")
skip-ssl
max-allowed-packet=1G
CNF
# The server numbers the transactions itself. In a cluster it refuses to be told.
client() { mariadb --defaults-extra-file="$work/client.cnf" --batch --binary-mode "$@"; }

DATASAFED_BACKEND_BASE_PATH="$DP_BACKUP_ROOT_PATH/$DP_BASE_BACKUP_NAME/${DP_TARGET_RELATIVE_PATH:-}" \
  datasafed pull /gtid "$work/gtid"
gtid="$(<"$work/gtid")"
done="$((10#0${gtid##*-}))"
until="$(date -d "$DP_RESTORE_TIME" +%s)"
echo "the backup ends with transaction $done"

# A changed row can be larger in the log than the server accepts in one statement.
packet="$(client --skip-column-names -e 'SELECT @@GLOBAL.max_allowed_packet; SET GLOBAL max_allowed_packet = 1073741824')"

# Transactions can't be replayed twice, so a second attempt must not start.
client -e 'CREATE TABLE mysql.kubenice_replay (started DATETIME) ENGINE=InnoDB' ||
  { echo "if the table exists, an earlier attempt stopped halfway; restore into a new database" >&2; exit 1; }

export DATASAFED_BACKEND_BASE_PATH="$DP_BACKUP_BASE_PATH"
datasafed list -f / | sed 's#^/##' | grep '^[0-9].*\.zst$' | sort >"$work/copies"
while IFS=- read -r from to begins <&3; do
  name="$from-$to-$begins" from=$((10#$from)) to=$((10#$to))
  ((to > done)) || continue
  ((${begins%.zst} <= until)) || break
  ((from <= done)) || { echo "transactions $((done + 1)) to $from are not in the repository" >&2; exit 1; }
  datasafed pull -d zstd-fastest "/$name" "$work/log"
  start=()
  ((from == done)) || start=("--start-position=${gtid%-*}-$done")
  mariadb-binlog "${start[@]}" --stop-datetime="$(date -d "@$until" '+%F %T')" "$work/log" |
    sed -E '/^\/\*M?!100001 SET @@session\.(gtid_domain_id|server_id|gtid_seq_no)=[^ ]+ ?\*\/(\/\*!\*\/)?;$/Id' | client
  echo "replayed transactions $((done + 1)) to $to"
  done=$to
done 3<"$work/copies"
client -e "DROP TABLE mysql.kubenice_replay; SET GLOBAL max_allowed_packet = $packet"
echo "the database is as it was at $DP_RESTORE_TIME"
