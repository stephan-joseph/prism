#!/usr/bin/env bash
# Copy the backups out of the AWS account to this Mac, so a wiped account cannot take the only copy with it.
# Prism and Account Radar both write to the same bucket (prism/ and prism/account-radar/). Run it daily, and before anything risky.
#
#   scripts/pull-backups.sh             pull the daily backups and the newest hourly backup of each app
#   scripts/pull-backups.sh --check     only say how old the newest copy on this Mac is (no AWS needed)
#
# Files go to ~/prism-backups/s3/<app>/ (private to you). Nothing is ever deleted from the bucket or from this Mac.
# They hold password hashes (and, for Account Radar, contract values): keep them private and never commit them.
# Settings: S3_BUCKET (or k8s/backup.local.env), DEST (default ~/prism-backups/s3), MAX_HOURS (26, how old before it warns).
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
DEST="${DEST:-$HOME/prism-backups/s3}"; MAX="${MAX_HOURS:-26}"
APPS=("prism:Prism" "prism/account-radar:Account Radar")   # prefix:name

newest_local() {   # prints the age in hours of the newest .tgz under DEST, or "none"
  local f; f="$(find "$DEST" -name '*.tgz' -type f -print0 2>/dev/null | xargs -0 ls -t 2>/dev/null | head -1)"
  [ -n "$f" ] || { echo none; return; }
  echo $(( ( $(date +%s) - $(stat -f %m "$f" 2>/dev/null || stat -c %Y "$f") ) / 3600 )) "$f"
}
report() {
  local r; r="$(newest_local)"
  if [ "$r" = none ]; then echo "No backup copy on this Mac yet in $DEST." >&2; return 1; fi
  local h="${r%% *}" f="${r#* }"
  echo "Newest copy on this Mac: $(basename "$f") (${h} hours old)"
  [ "$h" -le "$MAX" ] || { echo "STALE: older than $MAX hours. Run scripts/pull-backups.sh while the account is still there." >&2; return 1; }
}
if [ "${1:-}" = "--check" ]; then report; exit $?; fi

LOCAL="$HERE/k8s/backup.local.env"
if [ -z "${S3_BUCKET:-}" ] && [ -f "$LOCAL" ]; then S3_BUCKET="$(sed -n 's/^S3_BUCKET=//p' "$LOCAL" | head -1)"; fi
BUCKET="${S3_BUCKET:?Set S3_BUCKET or fill in k8s/backup.local.env}"
mkdir -p "$DEST"; chmod 700 "$HOME/prism-backups" "$DEST" 2>/dev/null || true
umask 077
ERR="$(mktemp)"; trap 'rm -f "$ERR"' EXIT
status=0
for entry in "${APPS[@]}"; do
  prefix="${entry%%:*}"; name="${entry#*:}"; dir="$DEST/$(echo "$prefix" | tr '/' '-')"; mkdir -p "$dir"
  if ! KEY="$(aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "$prefix/hourly/" --query 'sort_by(Contents||`[]`,&LastModified)[-1].Key' --output text 2>"$ERR")"; then
    if grep -q NoSuchBucket "$ERR"; then
      echo "The bucket $BUCKET does not exist any more. The account may have been wiped." >&2
    else echo "Could not read the bucket:" >&2; cat "$ERR" >&2; fi
    report || true; exit 2
  fi
  if [ -z "$KEY" ] || [ "$KEY" = None ]; then echo "$name: no hourly backup found under $prefix/hourly/ (skipped)."; continue; fi
  if [ -e "$dir/$(basename "$KEY")" ]; then echo "$name: newest hourly backup already here ($(basename "$KEY"))."
  else aws s3 cp "s3://$BUCKET/$KEY" "$dir/$(basename "$KEY")" --only-show-errors && echo "$name: copied $(basename "$KEY")" || { echo "$name: the copy failed." >&2; status=1; }; fi
  aws s3 sync "s3://$BUCKET/$prefix/daily/" "$dir/daily/" --only-show-errors 2>"$ERR" || { echo "$name: daily sync failed:" >&2; cat "$ERR" >&2; status=1; }
done
report || status=1
exit $status
