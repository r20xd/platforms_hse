#!/usr/bin/env bash

cd "$(dirname "$0")" || exit
stat -c 'CSV: %s байт' /srv/gpfdist/taxi_small.csv
psql -X -w -U team13 -d idp -P pager=off -v ON_ERROR_STOP=1 \
    -f check.sql -f hourly.sql || exit
python3 dashboard.py
