-- Writes every extra copy of an event to a new table, so that you can check
-- the list by hand. It changes no order and no event.
--
-- Only for a table where event_id is the ID of one message. If it is a payment
-- or order number, two real part payments can look like copies here.
--
-- A copy equals an earlier row in every column except the row number and the
-- two times. All other rows, and rows with an empty event_id, are left out:
-- look at those by hand.
CREATE TABLE extra_credits AS
SELECT copy.id AS payment_event_id, copy.event_id, copy.order_id, copy.amount_cents,
       true AS take_off
FROM payment_events copy
WHERE trim(copy.event_id) <> '' AND EXISTS (
  SELECT 1 FROM payment_events first
  WHERE first.event_id = copy.event_id
    AND first.order_id = copy.order_id
    AND first.amount_cents = copy.amount_cents
    AND first.id < copy.id
    -- all other columns must be equal too, except the ones named here:
    AND to_jsonb(first) - '{id,created_at,updated_at}'::text[]
      IS NOT DISTINCT FROM to_jsonb(copy) - '{id,created_at,updated_at}'::text[]
);
