#!/usr/bin/env bash
# After a reboot: compares against the snapshot from pre-reboot-snapshot.sh and
# checks kernel, Tailscale, sshd, ufw, DOCKER-USER, containers, pm2, ports and
# the sites in SITES_CHECK. Mails the result.
#
# Cron:  @reboot <repo>/scripts/post-reboot-check.sh
# Only does anything if ~/.post-reboot-check exists (pre-reboot-snapshot.sh sets
# it) and removes it when done. Test without waiting or mailing:
#   WAIT=0 NO_MAIL=1 post-reboot-check.sh <snapshot-folder>
set -uo pipefail
. "$(dirname "$(readlink -f "$0")")/lib.sh"

FLAG="$HOME/.post-reboot-check"
if [ $# -ge 1 ]; then B="$1"; elif [ -f "$FLAG" ]; then B="$(cat "$FLAG")"; else exit 0; fi
rm -f "$FLAG"

LOG="$LOG_DIR/post-reboot-check-$(date -u +%F-%H%M).log"
FAIL=0
ok()  { echo "OK    $*"; }
bad() { echo "FAIL  $*"; FAIL=1; }

sleep "${WAIT:-180}"   # let docker, pm2 and the databases come up

{
  echo "=== Post-reboot check $(date -u '+%F %T') UTC — booted $(uptime -s) ==="
  NEWEST="$(ls /boot/vmlinuz-* | sed 's|/boot/vmlinuz-||' | sort -V | tail -1)"
  [ "$(uname -r)" = "$NEWEST" ] && ok "kernel $(uname -r)" || bad "kernel $(uname -r), newest installed is $NEWEST"

  TS_IP="$(tailscale ip -4 2>/dev/null)"
  [ "$TS_IP" = "$TAILSCALE_IP" ] && ok "tailscale up ($TS_IP)" || bad "tailscale: ip '$TS_IP'"
  sudo ss -tln | grep -q ":$SSH_PORT " && ok "sshd listening on $SSH_PORT" || bad "sshd not listening on $SSH_PORT"
  [ "$(sudo sshd -T | awk '/^permitrootlogin /{print $2}')" = "no" ] && ok "PermitRootLogin no" || bad "PermitRootLogin is not 'no'"

  CUR="$(sudo iptables -S DOCKER-USER 2>/dev/null)"
  [ "$CUR" = "$(cat "$B/docker-user.txt")" ] && ok "DOCKER-USER rule same as before" || { bad "DOCKER-USER rule differs:"; echo "$CUR" | sed 's/^/      /'; }
  sudo ufw status | diff -q - "$B/ufw.txt" >/dev/null && ok "ufw rules unchanged" || bad "ufw changed"

  MISSING="$(comm -23 "$B/containers.txt" <(docker ps --format '{{.Names}}' | sort))"
  [ -z "$MISSING" ] && ok "all $(wc -l < "$B/containers.txt") containers up" || bad "containers down: $(echo $MISSING)"
  UNHEALTHY="$(docker ps --filter health=unhealthy --format '{{.Names}}')"
  [ -z "$UNHEALTHY" ] && ok "no unhealthy containers" || bad "unhealthy: $(echo $UNHEALTHY)"

  PM2="$(pm2 jlist 2>/dev/null | python3 -c 'import json,sys;[print(p["name"]) for p in json.load(sys.stdin) if p["pm2_env"]["status"]=="online"]' | sort)"
  MISSING="$(comm -23 "$B/pm2.txt" <(echo "$PM2"))"
  [ -z "$MISSING" ] && ok "all $(wc -l < "$B/pm2.txt") pm2 apps online" || bad "pm2 down: $(echo $MISSING)"

  # Ports from before that are missing, not counting Tailscale or ephemeral ones on
  # loopback (containerd picks one at random on each boot, range 32768-60999).
  MISSING="$(comm -23 "$B/listening.txt" <(sudo ss -tlnp | awk 'NR>1{print $4}' | sort -u) | grep -v '^100\.\|^\[fd7a' \
    | grep -Ev '^127\.0\.0\.1:(3[3-9][0-9]{3}|[4-5][0-9]{4}|60[0-9]{3}|327(6[89]|[7-9][0-9])|32[89][0-9]{2})$')"
  [ -z "$MISSING" ] && ok "all previous ports listening" || bad "missing ports: $(echo $MISSING)"

  for u in ${SITES_CHECK:-}; do
    url="${u%:*}"; want="${u##*:}"
    got="$(curl -s -o /dev/null -m 20 -w '%{http_code}' "$url")"
    [ "$got" = "$want" ] && ok "$url $got" || bad "$url returned $got (expected $want)"
  done
  echo
  [ $FAIL -eq 0 ] && echo "RESULT: all OK" || echo "RESULT: there are failures"
} > "$LOG" 2>&1

[ -n "${NO_MAIL:-}" ] && { cat "$LOG"; exit $FAIL; }
notify "Post-reboot $([ $FAIL -eq 0 ] && echo OK || echo WITH FAILURES) — $(date -u +%F)" "$(cat "$LOG")"
exit $FAIL
