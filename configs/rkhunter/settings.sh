#!/usr/bin/env bash
# rkhunter settings. Run once, after `apt install rkhunter`.
# See PLAYBOOK.md, step 6, for why each one is needed.
set -e
# Debian ships it disabled: without this `rkhunter --update` fails.
sudo sed -i 's/^UPDATE_MIRRORS=.*/UPDATE_MIRRORS=1/; s/^MIRRORS_MODE=.*/MIRRORS_MODE=0/; s/^WEB_CMD=.*/WEB_CMD=""/' /etc/rkhunter.conf
# The daily run is done by scripts/rkhunter-report.sh (there is no local MTA); the
# database updates itself via cron.weekly, and APT_AUTOGEN regenerates the baseline
# after every apt run (with false, every upgrade floods the mail with false positives).
sudo sed -i 's/^CRON_DAILY_RUN=.*/CRON_DAILY_RUN="false"/; s/^CRON_DB_UPDATE=.*/CRON_DB_UPDATE="true"/; s/^REPORT_EMAIL=.*/REPORT_EMAIL=""/; s/^APT_AUTOGEN=.*/APT_AUTOGEN="true"/' /etc/default/rkhunter
# Ubuntu false positives (legitimate hidden files). If others show up, add them
# too, after confirming they belong to the system.
grep -q '^ALLOWHIDDENFILE=/etc/.resolv.conf.systemd-resolved.bak' /etc/rkhunter.conf || \
  printf 'ALLOWHIDDENFILE=/etc/.resolv.conf.systemd-resolved.bak\nALLOWHIDDENFILE=/etc/.updated\n' | sudo tee -a /etc/rkhunter.conf >/dev/null
sudo rkhunter --update || true
sudo rkhunter --propupd
