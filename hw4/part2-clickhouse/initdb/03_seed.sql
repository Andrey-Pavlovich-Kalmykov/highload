INSERT INTO default.events (event_time, event_type, user_id, country, amount)
SELECT
    event_time,
    event_type,
    user_id,
    country,
    if(
        event_type IN ('view', 'click'),
        toDecimal64(0, 2),
        toDecimal64(round(least(exp(3.5 + 1.1 * randNormal(0, 1)), 50000.0), 2), 2)
    ) AS amount
FROM
(
    SELECT
        toDateTime('2026-09-01 00:00:00') + (rand(1) % (90 * 86400)) AS event_time,
        multiIf(
            (rand(2) % 100) < 55, 'view',
            (rand(2) % 100) < 77, 'click',
            (rand(2) % 100) < 89, 'add_to_cart',
            (rand(2) % 100) < 97, 'purchase',
            'refund'
        ) AS event_type,
        1 + toUInt64(floor(pow((cityHash64(number, 7) % 1000000) / 1000000.0, 2) * 100000)) % 100000 AS user_id,
        ['RU', 'US', 'DE', 'GB', 'FR', 'JP', 'BR', 'IN'][1 + (rand(3) % 8)] AS country
    FROM numbers(10000000)
);
