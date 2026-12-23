#!/bin/bash
set -eo pipefail
export PATH="$PATH:$DP_DATASAFED_BIN_PATH"
export DATASAFED_BACKEND_BASE_PATH="$DP_BACKUP_BASE_PATH"

if [ -e "$DATA_DIR" ]; then
  echo "$DATA_DIR already exists, not overwriting it" >&2
  exit 1
fi
# On the data volume, so that files are moved and not copied. An earlier attempt may have left some.
backup_dir="$DATA_DIR.backup"
restored_dir="$DATA_DIR.restored"
rm -rf "$backup_dir" "$restored_dir"
mkdir "$backup_dir"
cd "$backup_dir"

datasafed pull -d zstd-fastest "$DP_BACKUP_NAME.mbstream.zst" - | mbstream -x
mariadb-backup --prepare --target-dir="$backup_dir"
mariadb-backup --move-back --target-dir="$backup_dir" --datadir="$restored_dir"
cd /
rm -rf "$backup_dir"
# mysql, as the server runs.
chown -R 999:999 "$restored_dir"
# Last, so that the server never starts on half a restore.
mv "$restored_dir" "$DATA_DIR"
