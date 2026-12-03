#!/usr/bin/env bash
# Weekly update of the Docker Compose projects in DOCKER_PROJECTS
# (pull + up -d) and image cleanup. Mail ONLY if something fails.
# WordPress sites don't go here: their daily update (wp-update.sh) takes a
# pre-update dump and runs a health check.
set -uo pipefail
. "$(dirname "$(readlink -f "$0")")/lib.sh"

LOG="$LOG_DIR/docker-update-$(date +%F).log"
log() { echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }
FAILED=()

log "=== Docker update start ==="
for dir in ${DOCKER_PROJECTS:-}; do
  name=$(basename "$dir")
  cd "$dir" 2>/dev/null || { log "$name: ERROR $dir does not exist"; FAILED+=("$name"); continue; }
  docker compose pull >> "$LOG" 2>&1 || { log "$name: ERROR pull"; FAILED+=("$name"); continue; }
  docker compose up -d >> "$LOG" 2>&1 || { log "$name: ERROR up"; FAILED+=("$name"); continue; }
  log "$name: OK"
done
docker image prune -f >> "$LOG" 2>&1
log "=== End ==="
find "$LOG_DIR" -type f -name 'docker-update-*.log' -mtime +60 -delete

if [ ${#FAILED[@]} -gt 0 ]; then
  notify "⚠️ Docker update failed: ${FAILED[*]}" "Server: $(hostname)
Failed: ${FAILED[*]}
Log: $LOG

$(tail -40 "$LOG")"
  exit 1
fi
