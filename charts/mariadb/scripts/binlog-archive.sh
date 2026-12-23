#!/bin/bash
# Copies the binary logs of a server to the backup repository until it is told to stop. The name of a copy says
# which transactions it has: the number of the last one before it, of the last one in it, and when it begins. All
# nodes of a cluster number them the same, so it doesn't matter from which node a copy comes.
set -euo pipefail
export PATH="$PATH:$DP_DATASAFED_BIN_PATH" TZ=UTC
export DATASAFED_BACKEND_BASE_PATH="$DP_BACKUP_BASE_PATH"
trap 'exit 0' TERM
work="$(umask 077; mktemp -d)"

quoted() { printf '%s' "$1" | sed 's/[\\"]/\\&/g; s/^/"/; s/$/"/'; }
cat >"$work/client.cnf" <<CNF
[client]
host=$(quoted "$DP_DB_HOST")
port=$DP_DB_PORT
user=$(quoted "$DP_DB_USER")
password=$(quoted "$DP_DB_PASSWORD")
skip-ssl
CNF
sql() { mariadb --defaults-extra-file="$work/client.cnf" --connect-timeout=10 --batch --skip-column-names -e "$1"; }
# number GTID prints the last part of a transaction's ID, such as 7 of 0-1-7.
number() { local gtid="${1##*,}"; echo "$((10#0${gtid##*-}))"; }

until sql 'SELECT 1' >/dev/null; do sleep 5 & wait $!; done
files="$(datasafed list -f /)"
mapfile -t have < <(grep -oE '[0-9-]+\.zst$' <<<"$files" | sort)
# In a repository on a file system, a job that was killed leaves part of its last copy under the full name.
if ((${#have[@]} > 0)); then
  datasafed pull "/${have[-1]}" "$work/last" # ends the script when the repository doesn't answer
  if ! datasafed pull -d zstd-fastest "/${have[-1]}" "$work/last" || [[ ! -s "$work/last" ]]; then
    echo "${have[-1]} is not complete, so it is copied again"
    datasafed rm "/${have[-1]}"
    unset 'have[-1]'
  fi
  rm "$work/last"
fi

while :; do
  # A query that fails ends the script, so that the time until which a restore is possible stands still. In a
  # cluster this one waits until the node has all that was committed before, and fails when it lost the others.
  now="$(date +%s)"
  gtid="$(sql "SET SESSION wsrep_sync_wait = 1; SELECT @@gtid_binlog_pos FROM (SELECT COUNT(*) FROM mysql.db) t")"
  position="$(number "$gtid")"
  archived=0
  ((${#have[@]} == 0)) || IFS=- read -r _ archived _ <<<"${have[-1]}"
  archived=$((10#$archived))
  # Only a log that the server has finished can be copied.
  ((position <= archived)) || sql 'FLUSH NO_WRITE_TO_BINLOG BINARY LOGS'

  names="$(sql 'SHOW BINARY LOGS')"
  mapfile -t logs < <(cut -f 1 <<<"$names")
  for ((i = 0; i < ${#logs[@]} - 1; i++)); do
    range="$(sql "SELECT CONCAT('.', BINLOG_GTID_POS('${logs[i]}', 4)), CONCAT('.', BINLOG_GTID_POS('${logs[i + 1]}', 4))")"
    read -r from to <<<"$range"
    from="$(number "${from#.}")" to="$(number "${to#.}")"
    ((to > from && to > archived)) || continue
    mariadb-binlog --defaults-extra-file="$work/client.cnf" --read-from-remote-server --raw --result-file="$work/" "${logs[i]}"
    # The first event of a log starts at byte 4 with its time.
    begins="$(od -An -tu4 -j4 -N4 "$work/${logs[i]}" | tr -d ' ')"
    name="$(printf '%020d-%020d-%d.zst' "$from" "$to" "$begins")"
    datasafed push -z zstd-fastest "$work/${logs[i]}" "/$name"
    rm "$work/${logs[i]}"
    echo "copied transactions $((from + 1)) to $to"
    have+=("$name")
    archived=$to
  done
  complete=""
  if ((archived >= position)); then complete=1; else echo "the server has no log of the transactions $((archived + 1)) to $position" >&2; fi

  # A copy can go when the one after it is old enough too.
  while ((${#have[@]} > 1 && ${DP_TTL_SECONDS:-0} > 0)); do
    begins="${have[1]##*-}"
    ((${begins%.zst} < now - DP_TTL_SECONDS)) || break
    datasafed rm "/${have[0]}"
    have=("${have[@]:1}")
  done

  if [[ -n "$complete" ]] && ((${#have[@]} > 0)); then
    # The range starts after the last gap. There is one when nothing was copied until the server removed a log.
    first="${have[-1]}"
    for ((i = ${#have[@]} - 2; i >= 0; i--)); do
      IFS=- read -r from _ <<<"$first"
      IFS=- read -r _ to _ <<<"${have[i]}"
      ((10#$from <= 10#$to)) || break
      first="${have[i]}"
    done
    begins="${first##*-}"
    size="$(datasafed stat / | awk '/TotalSize/ { print $2 }')"
    printf '{"totalSize":"%s","timeRange":{"start":"%s","end":"%s"}}\n' "$size" \
      "$(date -d "@${begins%.zst}" +%FT%TZ)" "$(date -d "@$now" +%FT%TZ)" >"$DP_BACKUP_INFO_FILE"
  fi
  sleep "${DP_ARCHIVE_INTERVAL:-60s}" & wait $!
done
