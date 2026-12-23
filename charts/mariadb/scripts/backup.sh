#!/bin/bash
set -eo pipefail
export PATH="$PATH:$DP_DATASAFED_BIN_PATH"
export DATASAFED_BACKEND_BASE_PATH="$DP_BACKUP_BASE_PATH"

client_cnf="$(umask 077; mktemp)"
# KubeBlocks' progress container waits for the info file, or for the .exit file of a failure.
on_exit() {
  code=$?
  rm -f "$client_cnf"
  if [ "$code" -ne 0 ]; then
    echo "backup failed with exit code $code" >&2
    touch "$DP_BACKUP_INFO_FILE.exit"
  fi
}
trap on_exit EXIT

quoted() { printf '%s' "$1" | sed 's/[\\"]/\\&/g; s/^/"/; s/$/"/'; }
cat >"$client_cnf" <<CNF
[client]
user=$(quoted "${DP_DB_USER:?}")
password=$(quoted "${DP_DB_PASSWORD:?}")
CNF

# During an upgrade the policy already names the new version while the old server still runs.
server="$(mariadb --defaults-extra-file="$client_cnf" --skip-ssl --host="$DP_DB_HOST" --port="$DP_DB_PORT" \
  --batch --skip-column-names -e 'SELECT VERSION()')"
if [[ "$server" != "$IMAGE_TAG"-* ]]; then
  echo "the server runs $server, which mariadb-backup $IMAGE_TAG must not back up" >&2
  exit 1
fi

mariadb-backup --defaults-extra-file="$client_cnf" --backup --stream=mbstream --skip-ssl \
  --host="$DP_DB_HOST" --port="$DP_DB_PORT" --datadir="$DATA_DIR" |
  datasafed push -z zstd-fastest - "/$DP_BACKUP_NAME.mbstream.zst"

total_size="$(datasafed stat / | awk '/TotalSize/ { print $2 }')"
echo "{\"totalSize\":\"$total_size\"}" >"$DP_BACKUP_INFO_FILE"
