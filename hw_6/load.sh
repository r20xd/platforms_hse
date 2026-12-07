#!/usr/bin/env bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

csv_file="$(mktemp /srv/gpfdist/team13/team13_XXXXXX.csv)" || exit
trap 'rm -f -- "$csv_file"' EXIT
cp /srv/gpfdist/taxi_small.csv "$csv_file" && chmod a+r "$csv_file" || exit
csv_bytes="$(stat -c %s "$csv_file")" || exit

metadata="$(python3 - "$csv_file" <<'PY'
import csv
import json
import re
import sys

fields = {
    "tpeppickupdatetime": ("pickup_at", "timestamp"),
    "lpeppickupdatetime": ("pickup_at", "timestamp"),
    "pickupdatetime": ("pickup_at", "timestamp"),
    "pickupat": ("pickup_at", "timestamp"),
    "pulocationid": ("pickup_zone_id", "integer"),
    "pickuplocationid": ("pickup_zone_id", "integer"),
    "pickupzoneid": ("pickup_zone_id", "integer"),
    "tripdistance": ("trip_distance", "numeric"),
    "totalamount": ("total_amount", "numeric"),
    "amountcents": ("amount_cents", "numeric"),
}

with open(sys.argv[1], encoding="utf-8-sig", newline="") as source:
    reader = csv.reader(source, strict=True)
    header = next(reader, [])
    columns = [fields.get(re.sub(r"[^a-z0-9]", "", name.lower()), (name, "text"))
               for name in header]
    names = {name for name, _ in columns}
    missing = {"pickup_at", "pickup_zone_id", "trip_distance"} - names
    if not names & {"total_amount", "amount_cents"}:
        missing.add("total_amount или amount_cents")
    if missing:
        sys.exit(f"В CSV не найдены колонки для анализа: {', '.join(sorted(missing))}. Заголовок: {header}")
    if len(names) != len(header) or any(not 0 < len(name.encode("utf-8")) <= 63 for name in names):
        sys.exit(f"Пустые, повторяющиеся или слишком длинные имена колонок CSV: {header}")

    rows = sum(1 for row in reader if row)
    print(rows, json.dumps(columns))
PY
)" || exit
read -r csv_rows csv_columns <<< "$metadata"

psql -X -w -U team13 -d idp -P pager=off -v ON_ERROR_STOP=1 \
    -v csv_url="gpfdist://team-05-en:8081/team13/${csv_file##*/}" \
    -v csv_rows="$csv_rows" -v csv_bytes="$csv_bytes" -v csv_columns="$csv_columns" \
    -f "$SCRIPT_DIR/load.sql" || exit

rm -- "$csv_file" || exit
trap - EXIT
printf 'CSV удалён: %s\n' "$csv_file"
