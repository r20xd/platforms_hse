SELECT current_user, current_database();

SELECT gp_segment_id, count(*) AS segment_rows
FROM team13.team13_taxi
GROUP BY gp_segment_id
ORDER BY gp_segment_id;

SELECT count(*) AS trips, round(sum(total_amount), 2) AS revenue_usd
FROM team13.team13_taxi;

SELECT count(*) AS days, sum(trip_count) AS trips, sum(revenue) AS revenue_usd
FROM team13.team13_daily;

SELECT pg_total_relation_size('team13.team13_taxi') AS taxi_bytes,
       pg_total_relation_size('team13.team13_daily') AS daily_bytes;
