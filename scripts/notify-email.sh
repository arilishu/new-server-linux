#!/usr/bin/env bash
# Sends a mail via the Resend API. It is the ONLY alert channel of the server:
# there is no local MTA (postfix stays installed as a rkhunter dependency but is
# turned off).
#
# Usage: notify-email.sh "Subject" "body"
#        notify-email.sh "Subject" < file
#
# Config: NOTIFY_ENV (default ~/.config/notify/resend.env, chmod 600) with
#   RESEND_API_KEY=re_...   (key with send-ONLY permission, limited to the domain)
#   NOTIFY_FROM=noreply@mailing.example.com   (subdomain verified in Resend)
#   NOTIFY_TO=yo@example.com
# A project that must send from a different sender uses another file:
#   NOTIFY_ENV=~/.config/notify/resend-other.env notify-email.sh ...
set -uo pipefail

CFG="${NOTIFY_ENV:-$HOME/.config/notify/resend.env}"
[ -f "$CFG" ] && . "$CFG"
: "${RESEND_API_KEY:?missing RESEND_API_KEY in $CFG}" "${NOTIFY_FROM:?}" "${NOTIFY_TO:?}"

SUBJECT="${1:-(no subject)}"
if [ "${2:-}" != "" ]; then BODY="$2"; else BODY="$(cat)"; fi

PAYLOAD=$(SUBJECT="$SUBJECT" BODY="$BODY" FROM="$NOTIFY_FROM" TO="$NOTIFY_TO" python3 -c '
import os, json
print(json.dumps({"from": os.environ["FROM"], "to": [os.environ["TO"]],
                  "subject": os.environ["SUBJECT"], "text": os.environ["BODY"]}))')

curl -s -X POST https://api.resend.com/emails \
  -H "Authorization: Bearer ${RESEND_API_KEY}" \
  -H "Content-Type: application/json" \
  -d "$PAYLOAD"
