#!/usr/bin/env bash
# Before a PLANNED reboot: takes a snapshot of the state (containers, pm2 apps,
# DOCKER-USER rule, ufw, ports) and sets the flag so that, on boot,
# post-reboot-check.sh compares against it and mails the result.
#
# Usage: pre-reboot-snapshot.sh && sudo reboot
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/lib.sh"

B="$LOG_DIR/pre-reboot-$(date -u +%F-%H%M)"
mkdir -p "$B"
docker ps --format '{{.Names}}' | sort > "$B/containers.txt"
pm2 jlist 2>/dev/null | python3 -c 'import json,sys;[print(p["name"]) for p in json.load(sys.stdin) if p["pm2_env"]["status"]=="online"]' | sort > "$B/pm2.txt" || : > "$B/pm2.txt"
sudo iptables -S DOCKER-USER > "$B/docker-user.txt" 2>/dev/null || : > "$B/docker-user.txt"
sudo ufw status > "$B/ufw.txt"
sudo ss -tlnp | awk 'NR>1{print $4}' | sort -u > "$B/listening.txt"
echo "$B" > "$HOME/.post-reboot-check"
echo "Snapshot in $B. Flag set: post-reboot-check.sh will run on boot."
