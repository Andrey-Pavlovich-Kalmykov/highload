-- Query a: Number of events by event_type and toStartOfHour(event_time) (top 15 hours)
SELECT
    event_type,
    toStartOfHour(event_time) AS hour_bucket,
    count() AS events_count
FROM default.events
GROUP BY event_type, hour_bucket
ORDER BY hour_bucket ASC, events_count DESC
LIMIT 15;

-- Query b: Top-10 users by sum(amount) among purchase
SELECT
    user_id,
    count() AS purchases_count,
    sum(amount) AS total_amount
FROM default.events
WHERE event_type = 'purchase'
GROUP BY user_id
ORDER BY total_amount DESC
LIMIT 10;

-- Query c: quantiles(0.5, 0.9, 0.99)(amount) by country (for paid events)
SELECT
    country,
    count() AS total_events,
    quantiles(0.5, 0.9, 0.99)(amount) AS amount_quantiles
FROM default.events
GROUP BY country
ORDER BY country ASC;
