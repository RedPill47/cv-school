#!/usr/bin/env bash
# Nightly job on pop-os (systemd user timer cv-school-nightly.timer):
#   1. full backup of the database (admin_export) to ~/.local/share/cv-school/backups,
#      keeps the last 14,
#   2. maintenance(): deletes expired dossiers and keeps the free Supabase project awake.
# The GitHub Action does step 2 as well; either one is enough.
set -uo pipefail
REPO="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
cfg() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$REPO/config.json" "$1"; }
URL="$(cfg url)"; KEY="$(cfg key)"
SECRET_FILE="${CV_BACKUP_KEY_FILE:-$HOME/.config/cv-school/backup-key}"
DIR="${CV_BACKUP_DIR:-$HOME/.local/share/cv-school/backups}"
KEEP=14
fail=0

umask 077
mkdir -p "$DIR"
tmp="$(mktemp "$DIR/.partial.XXXXXX")"
trap 'rm -f "$tmp"' EXIT

# The key goes in the request body (from stdin), never on a command line.
if python3 -c 'import json,sys; print(json.dumps({"p_secret": open(sys.argv[1]).read().strip()}))' "$SECRET_FILE" \
   | curl -fsS --retry 3 --retry-delay 30 --retry-all-errors -X POST "$URL/rest/v1/rpc/admin_export" \
       -H "apikey: $KEY" -H "Content-Type: application/json" --data-binary @- \
   | gzip -9 > "$tmp" \
   && summary="$(gunzip -c "$tmp" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("%d teachers, %d dossiers, %d with photo" % (len(d["teachers"]), len(d["dossiers"]), sum(1 for x in d["dossiers"] if x.get("photo"))))')"; then
  out="$DIR/cv-school-$(date +%F).json.gz"
  mv "$tmp" "$out"
  echo "backup ok: $out ($(du -h "$out" | cut -f1)): $summary"
  ls -1t "$DIR"/cv-school-*.json.gz | tail -n +$((KEEP + 1)) | xargs -r rm -f
else
  echo "backup FAILED" >&2
  fail=1
fi

if res="$(curl -fsS --retry 3 --retry-delay 30 --retry-all-errors -X POST "$URL/rest/v1/rpc/maintenance" \
            -H "apikey: $KEY" -H "Content-Type: application/json" -d '{}')"; then
  echo "maintenance ok: $res"
else
  echo "maintenance FAILED" >&2
  fail=1
fi
exit $fail
