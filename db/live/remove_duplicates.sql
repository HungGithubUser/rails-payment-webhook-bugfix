-- Keeps the first row of every event, deletes the later copies and takes
-- their amounts off the orders they were credited to. One statement, so
-- either all of it happens or none of it.
--
-- It assumes every copy was credited, which is what the old handler did
-- (row and credit in one transaction). Check that for your own data first.
WITH extra AS (
  DELETE FROM payment_events copy
  WHERE EXISTS (
    SELECT 1 FROM payment_events first
    WHERE first.event_id = copy.event_id AND first.id < copy.id
  )
  RETURNING copy.order_id, copy.amount_cents
),
per_order AS (
  SELECT order_id, sum(amount_cents) AS credited_too_much
  FROM extra
  GROUP BY order_id
)
UPDATE orders
SET amount_paid_cents = amount_paid_cents - per_order.credited_too_much,
    updated_at = now() AT TIME ZONE 'UTC' -- Rails stores UTC
FROM per_order
WHERE orders.id = per_order.order_id;
