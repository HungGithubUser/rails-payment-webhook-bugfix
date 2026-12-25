-- Writes every extra copy of an event to a new table, so that you can check
-- the list by hand. It changes no order and no event.
--
-- A copy has the same event, the same order and the same amount as an earlier
-- row. Rows with another order or amount are left out: look at those by hand.
CREATE TABLE extra_credits AS
SELECT copy.id AS payment_event_id, copy.event_id, copy.order_id, copy.amount_cents,
       true AS take_off
FROM payment_events copy
WHERE EXISTS (
  SELECT 1 FROM payment_events first
  WHERE first.event_id = copy.event_id
    AND first.order_id = copy.order_id
    AND first.amount_cents = copy.amount_cents
    AND first.id < copy.id
);
