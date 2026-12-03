#!/usr/bin/env bash
# Runs rkhunter and sends mail ONLY if there are warnings. Replaces the
# package's daily cron, which sends via sendmail (and there is no local MTA).
set -uo pipefail
. "$(dirname "$(readlink -f "$0")")/lib.sh"

OUTDIR="${AUDIT_DIR:-$HOME/security-audits}"
LOG="${OUTDIR}/rkhunter-$(date -u +%F).log"
mkdir -p "$OUTDIR"

sudo /usr/bin/rkhunter --cronjob --report-warnings-only --appendlog > "$LOG" 2>&1
STATUS=$?
# Before accepting a change with `rkhunter --propupd`, verify the binaries are
# the packaged ones: `sudo dpkg -V coreutils util-linux diffutils` (no output = OK).
[ -s "$LOG" ] && notify "rkhunter — warnings — $(date -u +%F)" "$(cat "$LOG")

Before accepting with 'sudo rkhunter --propupd', verify the binaries with
'sudo dpkg -V <package>' (no output = identical to Ubuntu's)."
find "$OUTDIR" -type f -name 'rkhunter-*.log' -mtime +35 -delete
exit $STATUS
