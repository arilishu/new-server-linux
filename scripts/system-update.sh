#!/usr/bin/env bash
# Full OS update (apt dist-upgrade) and reboot if needed.
# Daily cron. Sends mail ONLY if apt fails or a reboot is about to happen; the
# updated packages are summarized by the weekly report.
#
# Reboot: /var/run/reboot-required is not enough. On the original server that
# file was never created and a new kernel went 9 days without being loaded. Here
# the running kernel is also compared with the newest one in /boot.
set -uo pipefail
. "$(dirname "$(readlink -f "$0")")/lib.sh"

DAY="$(date -u +%F)"
LOG="$LOG_DIR/system-update-${DAY}.log"
export DEBIAN_FRONTEND=noninteractive

# Each step saves its exit code: the exit of a { } block is that of its last
# command (an echo), so without this an apt failure would never be noticed.
STATUS=0
{
  echo "=== OS update $(date -u '+%F %T') UTC ==="
  sudo apt-get update || STATUS=$?
  sudo apt-get -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" dist-upgrade || STATUS=$?
  sudo apt-get -y autoremove --purge || STATUS=$?
  sudo apt-get -y clean || STATUS=$?
  echo "=== End $(date -u '+%F %T') UTC ==="
} > "$LOG" 2>&1

RUNNING="$(uname -r)"
NEWEST="$(ls /boot/vmlinuz-* 2>/dev/null | sed 's|/boot/vmlinuz-||' | sort -V | tail -1)"
REASON=""
[ -f /var/run/reboot-required ] && REASON="reboot-required: $(cat /var/run/reboot-required.pkgs 2>/dev/null | tr '\n' ' ')"
[ -n "$NEWEST" ] && [ "$RUNNING" != "$NEWEST" ] && REASON="${REASON:+$REASON; }kernel $RUNNING running, $NEWEST installed"

SUMMARY="$(grep -E '[0-9]+ upgraded' "$LOG" | tail -1)"
WILL_REBOOT=no
[ -n "$REASON" ] && [ "${AUTO_REBOOT:-yes}" = "yes" ] && [ "$STATUS" -eq 0 ] && WILL_REBOOT=yes

if [ "$STATUS" -ne 0 ] || [ -n "$REASON" ]; then
  notify "OS update $([ "$STATUS" -eq 0 ] && echo OK || echo ERROR) — ${DAY}" "Server: $(hostname)
apt result: exit ${STATUS}
Summary: ${SUMMARY:-no changes}
Reboot: ${REASON:-not needed}$([ "$WILL_REBOOT" = yes ] && echo ' — rebooting shortly')$([ -n "$REASON" ] && [ "$WILL_REBOOT" = no ] && echo ' — will NOT reboot on its own (AUTO_REBOOT=no or apt failed)')

--- last 30 lines of the log ---
$(tail -30 "$LOG")"
fi

find "$LOG_DIR" -type f -name 'system-update-*.log' -mtime +7 -delete

if [ "$WILL_REBOOT" = yes ]; then
  sleep 10
  sudo reboot
fi
exit $STATUS
