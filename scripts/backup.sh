#!/usr/bin/env bash
# Daily backup: dumps of the Docker databases + tarballs of the folders that
# can't be regenerated, with sha256, into one folder per day
# (BACKUP_DIR/YYYY-MM-DD/) and, if S3_REMOTE is set, a copy to S3 with rclone.
# Mail ONLY if something fails.
#
# What to back up: BACKUP_TARGETS (see backup-targets.example.sh).
# Restore: see PLAYBOOK.md, step 11.
set -uo pipefail
. "$(dirname "$(readlink -f "$0")")/lib.sh"

DAY="$(date -u +%F)"
OUT_DIR="$BACKUP_DIR/$DAY"
LOG="$OUT_DIR/backup.log"
mkdir -p "$OUT_DIR"
log() { echo "[$(date -u '+%F %T')] $*" | tee -a "$LOG"; }

declare -A PG_CONTAINERS=() MYSQL_CONTAINERS=() FILE_VOLUMES=() FILE_EXCLUDES=()
# shellcheck disable=SC1090
[ -f "$BACKUP_TARGETS" ] && . "$BACKUP_TARGETS"

FAILED=()
running() { docker ps --format '{{.Names}}' | grep -qx "$1"; }
seal() {  # seal file description
  # sha256 with the bare file name (not the path), so it verifies the same after downloading from S3.
  if [ -s "$1" ]; then (cd "$(dirname "$1")" && sha256sum "$(basename "$1")") > "$1.sha256"; log "  OK $(basename "$1") ($(du -h "$1" | cut -f1))"
  else log "  ERROR: $2 is empty"; rm -f "$1"; FAILED+=("$(basename "$1")"); fi
}

log "=== Backup $DAY ==="
for c in "${!PG_CONTAINERS[@]}"; do
  name="${PG_CONTAINERS[$c]%%:*}"; user="${PG_CONTAINERS[$c]##*:}"; out="$OUT_DIR/$name.sql.gz"
  running "$c" || { log "ERROR: $c is not running"; FAILED+=("$c"); continue; }
  log "pg_dumpall $c"
  docker exec "$c" pg_dumpall -U "$user" 2>>"$LOG" | gzip > "$out" || { log "  ERROR pg_dumpall"; rm -f "$out"; FAILED+=("$c"); continue; }
  seal "$out" "dump of $c"
done
for c in "${!MYSQL_CONTAINERS[@]}"; do
  db="${MYSQL_CONTAINERS[$c]}"; out="$OUT_DIR/$db-mariadb.sql.gz"
  running "$c" || { log "ERROR: $c is not running"; FAILED+=("$c"); continue; }
  log "mariadb-dump $c ($db)"
  docker exec "$c" sh -c 'exec mariadb-dump -uroot -p"$MARIADB_ROOT_PASSWORD" --single-transaction --routines --triggers --databases "$1"' _ "$db" 2>>"$LOG" | gzip > "$out"
  # A dump cut off halfway lacks the last line: don't accept it.
  zcat "$out" 2>/dev/null | tail -1 | grep -q "Dump completed" || { log "  ERROR incomplete dump"; rm -f "$out"; FAILED+=("$c"); continue; }
  seal "$out" "dump of $c"
done
for name in "${!FILE_VOLUMES[@]}"; do
  path="${FILE_VOLUMES[$name]}"; out="$OUT_DIR/$name.tar.gz"
  [ -d "$path" ] || { log "ERROR: $path does not exist"; FAILED+=("$name"); continue; }
  read -r -a pats <<< "${FILE_EXCLUDES[$name]:-}"; ex=(); for p in "${pats[@]}"; do ex+=(--exclude="$p"); done
  log "tar $path"
  tar -czf "$out" "${ex[@]}" -C "$(dirname "$path")" "$(basename "$path")" 2>>"$LOG" || { log "  ERROR tar"; rm -f "$out"; FAILED+=("$name"); continue; }
  seal "$out" "tar of $name"
done

if [ -n "${S3_REMOTE:-}" ]; then
  log "Uploading to $S3_REMOTE/$DAY"
  rclone copy "$OUT_DIR" "$S3_REMOTE/$DAY" 2>>"$LOG" && log "  OK" || { log "  ERROR upload"; FAILED+=("s3"); }
  if [ "${S3_RETENTION_DAYS:-0}" -gt 0 ]; then
    rclone delete "$S3_REMOTE" --min-age "${S3_RETENTION_DAYS}d" --rmdirs 2>>"$LOG" || log "  warning: S3 purge failed"
  fi
fi

find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name '????-??-??' -mtime +"${LOCAL_RETENTION_DAYS:-7}" -exec rm -rf {} +

if [ ${#FAILED[@]} -gt 0 ]; then
  log "=== Finished WITH ERRORS: ${FAILED[*]} ==="
  notify "⚠️ Backup with errors — $DAY" "Failed: ${FAILED[*]}
Log: $LOG

$(tail -40 "$LOG")"
  exit 1
fi
log "=== Finished OK ==="
