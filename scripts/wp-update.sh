#!/usr/bin/env bash
# Daily update of a Dockerized WordPress (configs/wordpress/).
#   1. pre-update dump of the database (SITE/backups/pre-update-*.sql.gz, 7 kept)
#   2. image patches within the pinned tags (compose pull + up)
#   3. core + database
#   4. plugins, themes (except your own) and translations
#   5. health check straight to the container
# Mail ONLY on failure, with the command to roll the database back.
#
# Usage: wp-update.sh /path/to/site   (reads /path/to/site/wp-update.env)
#   SITE_HOST=example.com          Host used for the health check request
#   DB_CONTAINER=site-db
#   WP_CONTAINER=site-wp
#   DB_NAME=site
#   LOCAL_PORT=8086                the 127.0.0.1:PORT from the compose file
#   EXCLUDE_THEMES="my-theme"      your own themes (not on wordpress.org)
#   CHECKS="/:themes/my-theme /wp-login.php:user_login"   path:text_that_must_appear
#   WOOCOMMERCE=yes                also runs `wp wc update`
#
# MAJOR version jumps (PHP 8.4, MariaDB 12) are NOT done here: they are a tag
# change in docker-compose.yml, tested beforehand.
set -uo pipefail
. "$(dirname "$(readlink -f "$0")")/lib.sh"

SITE_DIR="$(readlink -f "${1:?usage: wp-update.sh /path/to/site}")"
. "$SITE_DIR/wp-update.env"
cd "$SITE_DIR"
mkdir -p backups
LOG="$SITE_DIR/backups/update-$(date +%F).log"
exec > >(tee -a "$LOG") 2>&1

fail() {
  echo "[ERROR] $1"
  notify "⚠️ $SITE_HOST: WordPress update failed" "$(printf '%s\n\nLog: %s\n\n%s' "$1" "$LOG" "$(tail -60 "$LOG")")"
  exit 1
}

# --no-deps: without it, if the MariaDB image changed (all WordPress sites share
# it), `compose run` recreates the database container and the dump fails with
# MariaDB still starting up. Happened on the original server on 2026-10-18.
wp() { docker compose run --rm --no-deps -T wpcli wp "$@" 2> >(grep -v -E '^ *(Container|Network) ' >&2); }

wait_db() {  # up to 60 s
  for _ in $(seq 1 30); do
    docker exec "$DB_CONTAINER" sh -c 'mariadb-admin -uroot -p"$MARIADB_ROOT_PASSWORD" ping' >/dev/null 2>&1 && return 0
    sleep 2
  done
  return 1
}

versions() {
  printf "  PHP %s · MariaDB %s · WordPress %s\n" \
    "$(docker exec "$WP_CONTAINER" php -r 'echo PHP_VERSION;')" \
    "$(docker exec "$DB_CONTAINER" mariadb --version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+-MariaDB' | sed 's/-MariaDB//')" \
    "$(wp core version)"
}

echo "=== $(date '+%F %T') update $SITE_HOST ==="
versions

echo "==> 1/5 Pre-update dump"
wait_db || fail "MariaDB did not respond within 60 s; nothing was updated"
DUMP="backups/pre-update-$(date +%F).sql.gz"
docker exec "$DB_CONTAINER" sh -c 'exec mariadb-dump -uroot -p"$MARIADB_ROOT_PASSWORD" --single-transaction --routines --triggers --databases "$1"' _ "$DB_NAME" | gzip > "$DUMP" \
  && zcat "$DUMP" | tail -1 | grep -q "Dump completed" || fail "could not take the pre-update dump; nothing was updated"
ls -1t backups/pre-update-*.sql.gz | tail -n +8 | xargs -r rm -f
ls -1t backups/update-*.log | tail -n +31 | xargs -r rm -f

echo "==> 2/5 Images"
docker compose pull -q || fail "docker compose pull failed"
docker compose up -d || fail "docker compose up failed"
sleep 8
wait_db || fail "MariaDB did not respond after updating the images"

echo "==> 3/5 Core"
wp core update || fail "wp core update failed"
wp core update-db || fail "wp core update-db failed"
[ "${WOOCOMMERCE:-no}" = yes ] && { wp wc update || echo "  [warning] wp wc update failed"; }

echo "==> 4/5 Plugins, themes, translations"
wp plugin update --all || echo "  [warning] some plugin could not be updated"
EX=""; for t in ${EXCLUDE_THEMES:-}; do EX="${EX:+$EX,}$t"; done
wp theme update --all ${EX:+--exclude=$EX} || echo "  [warning] some theme could not be updated"
wp language core update || true
wp language plugin update --all || true
wp language theme update --all || true
versions

echo "==> 5/5 Health check"
# Straight to the container with the site's Host: independent of DNS and the cert.
# If an update is cut off halfway, WordPress stays in maintenance mode and
# everything returns 503.
check() {
  local path="${1%%:*}" want="${1#*:}" body code
  [ "$want" = "$1" ] && want=""
  body=$(curl -s --max-time 20 -H "Host: $SITE_HOST" -H 'X-Forwarded-Proto: https' -w '\n%{http_code}' "http://127.0.0.1:$LOCAL_PORT$path")
  code="${body##*$'\n'}"
  echo "  $path -> HTTP $code"
  [ "$code" = 200 ] || return 1
  [ -z "$want" ] || grep -q "$want" <<< "$body" || { echo "  missing \"$want\""; return 1; }
}
sleep 3
for c in ${CHECKS:-/}; do
  check "$c" || fail "the site does not respond properly after the update. Roll back the database:
zcat $SITE_DIR/$DUMP | docker exec -i $DB_CONTAINER sh -c 'mariadb -uroot -p\"\$MARIADB_ROOT_PASSWORD\"'"
done
echo "[OK] $(date '+%F %T') update finished"
