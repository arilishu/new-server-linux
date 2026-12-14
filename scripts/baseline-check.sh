#!/usr/bin/env bash
# Checks a server against the baseline (PLAYBOOK.md) and lists what passes and
# what doesn't. Changes nothing. Exit 1 if there is any FAIL.
#
# Usage: baseline-check.sh            (needs sudo; ~1 minute)
#        baseline-check.sh --no-sites (without requesting anything from the sites)
set -uo pipefail
. "$(dirname "$(readlink -f "$0")")/lib.sh"

NO_SITES=0; [ "${1:-}" = "--no-sites" ] && NO_SITES=1
F=0; W=0
ok()   { printf '  \033[32mOK\033[0m     %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m   %s\n' "$*"; F=$((F+1)); }
warn() { printf '  \033[33mWARN\033[0m   %s\n' "$*"; W=$((W+1)); }
sec()  { printf '\n%s\n' "$*"; }
chk()  { local msg="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$msg"; else bad "$msg"; fi; }

sec "1. System base"
SSHD="$(sudo sshd -T 2>/dev/null)"
sv() { awk -v k="$1" '$1==k{print $2}' <<< "$SSHD"; }
[ "$(sv port)" = "$SSH_PORT" ] && ok "sshd on port $SSH_PORT" || bad "sshd on port $(sv port), expected $SSH_PORT"
[ "$(sv permitrootlogin)" = no ] && ok "PermitRootLogin no" || bad "PermitRootLogin $(sv permitrootlogin)"
[ "$(sv passwordauthentication)" = no ] && ok "no password login" || bad "PasswordAuthentication $(sv passwordauthentication)"
[ "$(sv kbdinteractiveauthentication)" = no ] && ok "no keyboard-interactive" || bad "KbdInteractiveAuthentication $(sv kbdinteractiveauthentication)"
[ "$(sv maxauthtries)" -le 3 ] 2>/dev/null && ok "MaxAuthTries $(sv maxauthtries)" || warn "MaxAuthTries $(sv maxauthtries) (baseline: 3)"
case "$(sv kexalgorithms)" in mlkem768x25519-sha256*|sntrup761x25519-sha512*) ok "SSH prefers hybrid post-quantum key exchange";; *) bad "SSH does not prefer a post-quantum KEX: $(sv kexalgorithms | cut -d, -f1)";; esac
[ "$(sudo awk 'length($2)>0 && $2!~/^[*!]/' /etc/shadow 2>/dev/null | cut -d: -f1 | grep -cx root)" = 0 ] && ok "root without a usable password" || warn "root has a password"
[ -s /root/.ssh/authorized_keys ] 2>/dev/null && sudo test -s /root/.ssh/authorized_keys && warn "root has keys in authorized_keys" || ok "root without SSH keys"
chk "fail2ban active" systemctl is-active fail2ban
JAILS="$(sudo fail2ban-client status 2>/dev/null | sed -n 's/.*Jail list:\s*//p')"
grep -q sshd <<< "$JAILS" && grep -q recidive <<< "$JAILS" && ok "jails sshd + recidive" || bad "fail2ban jails: '$JAILS'"
chk "unattended-upgrades enabled" systemctl is-enabled unattended-upgrades
grep -q 'Unattended-Upgrade "1"' /etc/apt/apt.conf.d/20auto-upgrades 2>/dev/null && ok "daily security patches" || bad "20auto-upgrades does not enable Unattended-Upgrade"
chk "AppArmor loaded" sudo aa-enabled
RUN="$(uname -r)"; NEW="$(ls /boot/vmlinuz-* | sed 's|/boot/vmlinuz-||' | sort -V | tail -1)"
[ "$RUN" = "$NEW" ] && ok "kernel up to date ($RUN)" || warn "running $RUN but $NEW is installed: reboot needed"
swapon --show | grep -q . && ok "swap active ($(swapon --show=SIZE --noheadings | head -1 | tr -d ' '))" || warn "no swap"
chk "postfix off" bash -c '! systemctl is-active --quiet postfix'
sudo ss -tln | grep -qE ':25\s' && bad "something is listening on port 25" || ok "nothing listening on 25"

sec "2. Auditing"
chk "auditd active" systemctl is-active auditd
N="$(sudo auditctl -l 2>/dev/null | grep -vc '^No rules')"
[ "$N" -ge 20 ] && ok "$N auditd rules" || bad "auditd with $N rules (baseline: 20)"
grep -q '^CRON_DAILY_RUN="false"' /etc/default/rkhunter 2>/dev/null && grep -q '^APT_AUTOGEN="true"' /etc/default/rkhunter && ok "rkhunter: own daily run + APT_AUTOGEN" || bad "rkhunter not configured (/etc/default/rkhunter)"

sec "3. Network"
UFW="$(sudo ufw status verbose 2>/dev/null)"
grep -q 'Status: active' <<< "$UFW" && ok "ufw active" || bad "ufw inactive"
grep -q 'Default: deny (incoming)' <<< "$UFW" && ok "ufw: default deny incoming" || bad "ufw: incoming policy is not deny"
if grep -E "^$SSH_PORT/tcp" <<< "$UFW" | grep -qv 'on tailscale0'; then bad "SSH $SSH_PORT open outside Tailscale"; else ok "SSH only via Tailscale"; fi
if grep -E '^(80|443|80,443)/tcp|Nginx (Full|HTTP|HTTPS)' <<< "$UFW" | grep -v 'on tailscale0' | grep -q 'Anywhere'; then
  bad "80/443 open to anyone (should be Cloudflare only)"
else ok "80/443 without a rule open to anyone"; fi
NCF="$(grep -c '# cloudflare' <<< "$UFW")"
[ "$NCF" -ge 15 ] && ok "$NCF Cloudflare rules in ufw" || bad "only $NCF '# cloudflare' rules (run cloudflare-ips-update.sh)"
sudo iptables -S DOCKER-USER 2>/dev/null | grep -q -- "-i $PUBLIC_IFACE .*NEW -j DROP" && ok "DOCKER-USER drops new connections on $PUBLIC_IFACE" || bad "missing DOCKER-USER rule (Docker bypasses ufw)"
TS="$(tailscale ip -4 2>/dev/null)"
[ "$TS" = "$TAILSCALE_IP" ] && ok "Tailscale up ($TS)" || bad "Tailscale: '$TS', expected $TAILSCALE_IP"
# What listens on all interfaces beyond what is expected: ufw covers it, but it's
# better if it listens on 127.0.0.1 only.
OPEN="$(sudo ss -tlnpH | perl -ne '($l)=(split)[3]; ($p)=/users:\(\("([^"]+)"/; print "$l ($p)\n"' \
  | grep -E '^(0\.0\.0\.0|\*|\[::\]):' | grep -Ev "^[^ ]*:(80|443|$SSH_PORT) " | sort -u)"
[ -z "$OPEN" ] && ok "nothing else listens on all interfaces" || warn "listening on 0.0.0.0 (ufw/DOCKER-USER cover them): $(echo "$OPEN" | tr '\n' ';' | sed 's/;$//')"

sec "4. nginx and certificates"
chk "nginx -t" sudo nginx -t
[ -f /etc/nginx/conf.d/cloudflare-realip.conf ] && grep -q CF-Connecting-IP /etc/nginx/conf.d/cloudflare-realip.conf && ok "Cloudflare real IP (real_ip)" || bad "missing conf.d/cloudflare-realip.conf"
[ -f /etc/nginx/conf.d/security-headers.conf ] && [ -f /etc/nginx/snippets/security-headers.conf ] && ok "common security headers" || bad "missing the common headers (conf.d + snippets)"
grep -Rqs 'ssl_reject_handshake on' /etc/nginx/sites-enabled/ && ok "default server that rejects unknown Host" || bad "missing 000-default-reject"
sudo nginx -T 2>/dev/null | grep -E '^\s*ssl_protocols' | grep -qE 'TLSv1(\.1)?[ ;]' && bad "nginx accepts TLS 1.0/1.1 (ssl_protocols)" || ok "nginx only TLS 1.2/1.3"
# The worker user must own its temp dirs: if a proxied response is larger than
# the memory buffers it spills to a temp file, and if the worker can't write it
# nginx returns 502/520 intermittently (only on large responses). Seen 2026-12-14
# with dirs owned by 'nobody' while the worker ran as www-data.
NGX_USER="$(sudo nginx -T 2>/dev/null | awk '$1=="user"{print $2}' | tr -d ';' | head -1)"; NGX_USER="${NGX_USER:-www-data}"
NGX_BADTMP="$(sudo find /var/lib/nginx -maxdepth 3 -type d ! -user "$NGX_USER" 2>/dev/null | head -1)"
[ -z "$NGX_BADTMP" ] && ok "nginx temp dirs owned by worker ($NGX_USER)" || bad "nginx temp dir not owned by $NGX_USER (e.g. $NGX_BADTMP) → 502/520 on large proxied responses; fix: chown -R $NGX_USER /var/lib/nginx"
HTTP01="$(sudo grep -l '^authenticator = nginx\|^authenticator = webroot\|^authenticator = standalone' /etc/letsencrypt/renewal/*.conf 2>/dev/null | xargs -r -n1 basename | sed 's/\.conf$//')"
[ -z "$HTTP01" ] && ok "all certificates renew via DNS-01" || bad "renewing via HTTP-01 (with 80 closed they won't renew): $(echo $HTTP01)"
EXP="$(sudo find /etc/letsencrypt/live -mindepth 2 -maxdepth 2 -name cert.pem 2>/dev/null | while read -r c; do sudo openssl x509 -in "$c" -noout -checkend $((20*86400)) >/dev/null || basename "$(dirname "$c")"; done)"
[ -z "$EXP" ] && ok "no certificate expires in less than 20 days" || bad "expire in <20 days: $(echo $EXP)"

sec "5. Docker and apps"
grep -q '"max-size"' /etc/docker/daemon.json 2>/dev/null && ok "Docker rotates its logs" || warn "Docker without log rotation (daemon.json)"
UNH="$(docker ps --filter health=unhealthy --format '{{.Names}}' 2>/dev/null)"
[ -z "$UNH" ] && ok "no unhealthy containers" || bad "unhealthy: $(echo $UNH)"
PUB="$(docker ps --format '{{.Names}} {{.Ports}}' 2>/dev/null | grep -E '0\.0\.0\.0:|\[::\]:' | awk '{print $1}')"
[ -z "$PUB" ] && ok "no container publishes on 0.0.0.0" || warn "publishing on 0.0.0.0 (covered by DOCKER-USER; better 127.0.0.1): $(echo $PUB)"
if command -v pm2 >/dev/null; then
  DOWN="$(pm2 jlist 2>/dev/null | python3 -c 'import json,sys;[print(p["name"]) for p in json.load(sys.stdin) if p["pm2_env"]["status"]!="online"]')"
  [ -z "$DOWN" ] && ok "pm2 apps online" || bad "pm2 not online: $(echo $DOWN)"
fi

sec "6. Scheduled jobs and backups"
CRON="$(crontab -l 2>/dev/null)"
for job in backup system-update rkhunter-report cloudflare-ips-update post-reboot-check; do
  grep -v '^\s*#' <<< "$CRON" | grep -q "$job" && ok "cron: $job" || bad "cron: missing $job"
done
grep -v '^\s*#' <<< "$CRON" | grep -qE 'docker-update|update-all' && ok "cron: Docker update" || warn "cron: no weekly Docker update"
LAST="$(find "$BACKUP_DIR" -type f \( -name '*.sql.gz' -o -name '*.tar.gz' \) -printf '%T@\n' 2>/dev/null | sort -n | tail -1)"
if [ -n "$LAST" ]; then
  H=$(( ( $(date +%s) - ${LAST%.*} ) / 3600 ))
  [ "$H" -le 26 ] && ok "last backup ${H} h ago" || bad "last backup ${H} h ago"
else bad "no backups in $BACKUP_DIR"; fi
[ -n "${S3_REMOTE:-}" ] && { rclone lsd "$S3_REMOTE" >/dev/null 2>&1 && ok "S3 reachable ($S3_REMOTE)" || bad "cannot read $S3_REMOTE"; } || warn "no off-server copy (S3_REMOTE empty)"
[ -f "${NOTIFY_ENV:-}" ] && ok "mail alerts configured" || bad "missing $NOTIFY_ENV (no alerts)"

if [ "$NO_SITES" = 0 ] && [ -n "${SITES_CHECK:-}" ]; then
  sec "7. Sites (status code, headers, X-Powered-By)"
  for u in $SITES_CHECK; do
    url="${u%:*}"; want="${u##*:}"
    # Only the last response: some apps send a 103 Early Hints first.
    H="$(curl -s -m 20 -o /dev/null -D - "$url" | tr -d '\r' | awk '/^HTTP\//{b=""} {b=b $0 "\n"} END{printf "%s", b}')"
    code="$(head -1 <<< "$H" | awk '{print $2}')"
    miss=""
    for h in strict-transport-security x-content-type-options referrer-policy permissions-policy content-security-policy; do
      grep -qi "^$h:" <<< "$H" || miss="$miss $h"
    done
    grep -qiE '^x-frame-options:|frame-ancestors' <<< "$H" || miss="$miss x-frame-options"
    grep -qi '^strict-transport-security: max-age=0' <<< "$H" && miss="$miss hsts(max-age=0)"
    xpb="$(grep -i '^x-powered-by:' <<< "$H" | cut -d' ' -f2-)"
    if [ "$code" != "$want" ]; then bad "$url → $code (expected $want)"
    elif [ -n "$miss" ] || [ -n "$xpb" ]; then bad "$url → missing:${miss:- -}${xpb:+; X-Powered-By: $xpb}"
    else ok "$url $code, complete headers"; fi
  done
fi

printf '\nResult: %s failure(s), %s warning(s)\n' "$F" "$W"
[ "$F" -eq 0 ]
