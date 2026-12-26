# Rails bug fix example: a payment webhook credits an order twice

A constructed example, not client code. It shows how I handle a bug report:
reproduce it with a failing test, fix it, keep the test.

AI tools helped write the code, the tests and this text; the tests are what to trust, and you can run them yourself.

Rails 8.1, Ruby 4.0, PostgreSQL 18. Needs Docker, and git to get the files. Run it: `docker compose run --rm --build test` (details under "Run it").

## Symptom

A customer pays 50.00 once and the order shows 100.00 paid. It happens rarely,
never on a developer machine.

## Cause

Payment providers send an event at least once, sometimes twice at the same
moment. [The original handler](app/services/payments/credit_order_buggy.rb)
asks "have we seen this event?" and then records it. Two requests can both get
"no" and both credit the order. `validates :event_id, uniqueness: true` does
not help: it is the same SELECT-then-INSERT.

[The test that fails](test/services/credit_order_test.rb) releases two
threads, each with its own database connection, just before their INSERT.

## Fix

- [A unique index](db/migrate/20260101000002_make_payment_event_id_unique.rb)
  on `payment_events.event_id`: the database decides, not the application.
- [The new handler](app/services/payments/credit_order.rb) inserts the event
  with `ON CONFLICT DO NOTHING` and credits the order in the same transaction,
  so a failure halfway saves nothing. If no order row changes, for example
  because a soft-delete scope hides the order, it raises: the event is undone,
  the provider gets `404` and its retry can still credit the order.
- A duplicate still gets `200`, so the provider stops retrying. One with a
  different amount or order also logs a warning.
- An amount or an order id that is not a positive whole number gets `422`. Many providers send
  a refused event again for a while ([Stripe: up to three days](https://docs.stripe.com/webhooks#automatic-retries))
  and then stop. A real app should raise an alert, so that somebody looks at it before then.

## On a live app

**Do not use this repair, the index or the new handler if `event_id` can be the
same for two real payments.** It must hold the ID of one message. If it holds a
payment or order number, two part payments of the same amount look like copies:
the repair deletes one, and its check does not warn you.

The old code can add duplicates until the index exists, so the order matters:

1. Find duplicates ([find_duplicates.sql](db/live/find_duplicates.sql)):
   ```sql
   SELECT event_id, count(*) AS copies
   FROM payment_events
   GROUP BY event_id
   HAVING count(*) > 1
   ORDER BY event_id;
   ```
2. Make a backup, then correct the totals in three parts:
   - [list_extra_credits.sql](db/live/list_extra_credits.sql) writes the copies
     to a new table. It changes no order.
   - [check_extra_credits.sql](db/live/check_extra_credits.sql) shows each
     order now, after the correction, and what its events add up to. If the last
     two differ, find out why before you change anything: a refund, a
     correction by hand, or a copy that was never credited. If the order's
     total must stay as it is, set `take_off = false` on its rows. Their copies
     are still deleted.
   - Also compare the list with your provider's dashboard. A row that is a real
     payment must leave the list, or the next part deletes it:
     `DELETE FROM extra_credits WHERE payment_event_id = 456;`
   - [take_off_extra_credits.sql](db/live/take_off_extra_credits.sql) deletes
     the listed copies and takes their amounts off the orders. Run it in a
     transaction and commit soon: payments for these orders wait until you do.

   A row is listed only if every column except `id`, `created_at` and
   `updated_at` equals an earlier row, and never if its `event_id` is empty.
   Look at the other duplicates by hand; the index cannot be built while they are there.
3. Run the migration with the old code still live; it does not block writes.
   If a new duplicate arrived in the meantime, the migration fails and leaves an
   unfinished index that you cannot rely on. Repeat step 2 (rename the first
   list, it is your record) and run the migration again; it removes the unfinished index first.
   With the index the old code cannot credit twice: the losing request fails,
   saves nothing, and its retry gets `200`.
4. Deploy the new handler last. Its `ON CONFLICT` needs the index: without it,
   every payment fails.

[A test](test/db/live_migration_test.rb) runs steps 1 to 3, including the
failed build. [Two more](test/db/deploy_order_test.rb) show the old handler with
the index, and the new handler without it.

## Two related cases

The app does not have these. The tests change the schema and put it back.

- [Two events with different ids for one payment](test/db/two_events_one_payment_test.rb):
  a second unique index, on the payment id, stops the second credit. Leave
  `unique_by` out of the insert then, or the second event fails every time it is
  sent. Without `unique_by`, a missing index gives no error.
- [The webhook creates the order](test/db/webhook_creates_order_test.rb):
  insert the event first and create the order after it, in the same transaction,
  or each copy makes its own order.

## Run it

```
git clone https://github.com/HungGithubUser/rails-payment-webhook-bugfix.git
cd rails-payment-webhook-bugfix
```

Run the tests:

```
docker compose run --rm --build test
```

```
== payment handler: fixed ==
...................................
35 runs, 225 assertions, 0 failures, 0 errors, 0 skips
```

Against the original code and schema:

```
docker compose run --rm --build -e PAYMENT_HANDLER=buggy test
```

```
== payment handler: buggy ==
Failure:
CreditOrderTest#test_the_same_event_delivered_twice_at_the_same_moment_credits_once [test/services/credit_order_test.rb:53]:
order was credited twice.
Expected: 5000
  Actual: 10000

35 runs, 223 assertions, 1 failures, 0 errors, 0 skips
```

Seed and timing lines left out. Three runs of each gave the same result.

Clean up: `docker compose down --rmi local`.

## Left out

Signature checking and everything else a real app has.

## Author

Duong Quang Hung. I fix one bug at a time this way: [how it works](https://hunggithubuser.github.io/reliable-backend/bugfix.html).
