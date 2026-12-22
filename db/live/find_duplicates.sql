SELECT event_id, count(*) AS copies
FROM payment_events
GROUP BY event_id
HAVING count(*) > 1
ORDER BY event_id;
