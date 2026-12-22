# The fix: the database itself refuses a second row for the same event.
#
# Written for a table that is in use:
#
# - CONCURRENTLY builds and drops an index without blocking writes. It cannot
#   run inside a transaction, hence disable_ddl_transaction!.
# - The unique index is built under its own name before the old index is
#   dropped, so event_id is never without an index.
# - If the table holds duplicates, the build fails and PostgreSQL leaves an
#   INVALID index behind. Running the migration again drops that leftover
#   first. The README ("On a live app") shows how to remove the duplicates.
class MakePaymentEventIdUnique < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  PLAIN = "index_payment_events_on_event_id"
  UNIQUE = "index_payment_events_on_event_id_unique"

  def up
    drop_if_invalid(UNIQUE)
    add_index :payment_events, :event_id, unique: true, name: UNIQUE,
              algorithm: :concurrently, if_not_exists: true
    remove_index :payment_events, name: PLAIN, algorithm: :concurrently, if_exists: true
  end

  def down
    drop_if_invalid(PLAIN)
    add_index :payment_events, :event_id, name: PLAIN,
              algorithm: :concurrently, if_not_exists: true
    remove_index :payment_events, name: UNIQUE, algorithm: :concurrently, if_exists: true
  end

  private

  # "IF NOT EXISTS" would keep a half-built index, so it has to go first.
  def drop_if_invalid(name)
    invalid = select_value(<<~SQL)
      SELECT 1 FROM pg_index
      WHERE indexrelid = to_regclass(#{quote(name)}) AND NOT indisvalid
    SQL
    remove_index :payment_events, name: name, algorithm: :concurrently if invalid
  end
end
