-- One line per order that would change. "after" and "events_once" must be the
-- same. If not, something else changed the total: a refund, a correction by
-- hand, or a copy that was never credited.
-- Equal numbers do not prove that the listed rows are copies: a real payment
-- in the list gives equal numbers too. Compare with the provider's dashboard.
SELECT orders.id, orders.total_cents,
       orders.amount_paid_cents AS now,
       orders.amount_paid_cents - extra.cents AS after,
       kept.cents AS events_once
FROM orders
JOIN (
  SELECT order_id, sum(amount_cents) AS cents
  FROM extra_credits WHERE take_off GROUP BY order_id
) extra ON extra.order_id = orders.id
JOIN (
  SELECT order_id, sum(amount_cents) AS cents
  FROM payment_events
  WHERE id NOT IN (SELECT payment_event_id FROM extra_credits)
  GROUP BY order_id
) kept ON kept.order_id = orders.id
ORDER BY orders.id;
