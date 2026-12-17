SELECT to_char(pickup_at, 'HH24') AS pickup_hour,
       count(*) AS trips,
       round(sum(total_amount), 2) AS revenue_usd
FROM team13.team13_taxi
GROUP BY 1
ORDER BY 1;
