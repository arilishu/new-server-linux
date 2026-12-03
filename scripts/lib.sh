# Common functions for the server-baseline scripts. Load with:
#   . "$(dirname "$(readlink -f "$0")")/lib.sh"
BASELINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASELINE_ENV="${BASELINE_ENV:-$HOME/.config/server-baseline/baseline.env}"
if [ ! -f "$BASELINE_ENV" ]; then
  echo "Missing $BASELINE_ENV (copy from $BASELINE_DIR/baseline.env.example)" >&2
  exit 2
fi
# shellcheck disable=SC1090
. "$BASELINE_ENV"
SERVER_LABEL="${SERVER_LABEL:-VPS}"
LOG_DIR="${LOG_DIR:-$HOME/backups}"
mkdir -p "$LOG_DIR"

# notify "subject" "body"  — never fails (a mail that doesn't go out doesn't abort the script).
notify() {
  "$BASELINE_DIR/scripts/notify-email.sh" "[$SERVER_LABEL] $1" "$2" >/dev/null 2>&1 || true
}
