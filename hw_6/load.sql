BEGIN;

SELECT current_user, current_database();
SELECT current_user = 'team13' AND current_database() = 'idp' AS correct_connection \gset
\if :correct_connection
\else
DO $$ BEGIN RAISE EXCEPTION 'Ожидались учётная запись команды и БД idp'; END; $$;
\endif

SELECT max(column_name) FILTER (WHERE replace(lower(column_name), '_', '') = 'locationid') AS zone_id,
       max(column_name) FILTER (WHERE lower(column_name) = 'zone') AS zone_name
FROM information_schema.columns
WHERE table_schema = 'public' AND table_name = 'taxi_zones'
HAVING count(*) FILTER (WHERE replace(lower(column_name), '_', '') = 'locationid') > 0
   AND count(*) FILTER (WHERE lower(column_name) = 'zone') > 0
\gset

\echo gpfdist: :csv_url
SELECT format('CREATE EXTERNAL TABLE team13.team13_ext (%s) LOCATION (%L) FORMAT ''CSV'' (HEADER) ENCODING ''UTF8''',
              string_agg(format('%I %s', col->>0, col->>1), ', ' ORDER BY position),
              :'csv_url')
FROM json_array_elements(:'csv_columns'::json) WITH ORDINALITY AS columns(col, position)
\gexec

SELECT count(*) AS external_rows, count(*) = :'csv_rows'::bigint AS external_matches
FROM team13.team13_ext \gset
\echo CSV: :csv_rows строк. Внешняя таблица: :external_rows строк.
\if :external_matches
\else
DO $$ BEGIN RAISE EXCEPTION 'Число строк во внешней таблице отличается от CSV'; END; $$;
\endif

SELECT CASE WHEN bool_or(col->>0 = 'total_amount') THEN ''
            ELSE ', ext.amount_cents / 100 AS total_amount' END AS amount_projection
FROM json_array_elements(:'csv_columns'::json) AS col
\gset

CREATE TABLE team13.team13_taxi AS
SELECT row_number() OVER () AS load_row_id, ext.* :amount_projection
FROM team13.team13_ext AS ext
DISTRIBUTED BY (load_row_id);

SELECT gp_segment_id, count(*) AS segment_rows
FROM team13.team13_taxi
GROUP BY gp_segment_id
ORDER BY gp_segment_id;

WITH segments AS (
    SELECT gp_segment_id, count(*) AS segment_rows
    FROM team13.team13_taxi
    GROUP BY gp_segment_id
)
SELECT sum(segment_rows) AS internal_rows,
       round(max(segment_rows)::numeric / min(segment_rows), 2) AS max_min_ratio,
       coalesce(sum(segment_rows) = :'csv_rows'::bigint
                AND array_agg(gp_segment_id ORDER BY gp_segment_id) = ARRAY[0, 1]
                AND max(segment_rows) <= 2 * min(segment_rows), false) AS load_ok
FROM segments \gset
\echo Внутренняя таблица: :internal_rows строк. Отношение max/min: :max_min_ratio.
\if :load_ok
\else
DO $$ BEGIN RAISE EXCEPTION 'Проверьте количество строк и распределение по сегментам 0 и 1'; END; $$;
\endif

ANALYZE team13.team13_taxi;

SELECT extract(hour FROM pickup_at)::integer AS pickup_hour,
       count(*) AS trip_count, round(sum(total_amount), 2) AS revenue
FROM team13.team13_taxi
GROUP BY 1
ORDER BY 1;

SELECT t.pickup_zone_id, z.:"zone_name" AS pickup_zone,
       count(*) AS trip_count, round(sum(t.total_amount), 2) AS revenue
FROM team13.team13_taxi AS t
JOIN public.taxi_zones AS z ON t.pickup_zone_id = z.:"zone_id"::integer
GROUP BY 1, 2
ORDER BY trip_count DESC, t.pickup_zone_id
LIMIT 10;

CREATE TABLE team13.team13_daily AS
SELECT pickup_at::date AS trip_day, count(*) AS trip_count,
       round(sum(total_amount), 2) AS revenue,
       round(avg(trip_distance), 2) AS avg_distance
FROM team13.team13_taxi
GROUP BY 1
DISTRIBUTED BY (trip_day);

ANALYZE team13.team13_daily;
SELECT * FROM team13.team13_daily ORDER BY trip_day;
SELECT count(*) AS daily_rows, sum(trip_count) AS daily_trips FROM team13.team13_daily;

DROP EXTERNAL TABLE team13.team13_ext;
SELECT to_regclass('team13.team13_ext') IS NULL AS external_removed,
       :'csv_bytes'::bigint AS csv_bytes,
       pg_total_relation_size('team13.team13_taxi') AS taxi_bytes,
       pg_total_relation_size('team13.team13_daily') AS daily_bytes;

COMMIT;
