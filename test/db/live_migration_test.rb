require "test_helper"
require Rails.root.join("db/migrate/20260101000002_make_payment_event_id_unique")

# Runs the unique-index migration the way a live database would meet it:
# on a table that already holds the duplicates the bug produced.
# The cleanup is the SQL in db/live, the same files the README points to.
class LiveMigrationTest < ActiveSupport::TestCase
  # CREATE INDEX CONCURRENTLY cannot run inside a transaction.
  self.use_transactional_tests = false

  PLAIN = MakePaymentEventIdUnique::PLAIN
  UNIQUE = MakePaymentEventIdUnique::UNIQUE

  setup do
    @verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    @started_with_fix = index_state(UNIQUE) == :valid
    migrate(:down) # every test starts from the schema before the fix
  end

  teardown do
    PaymentEvent.delete_all
    Order.delete_all
    migrate(@started_with_fix ? :up : :down) # leave the schema as it was found
    ActiveRecord::Migration.verbose = @verbose
  end

  test "duplicates stop the index build, and after the cleanup the same migration succeeds" do
    paid_three_times = Order.create!(total_cents: 5_000, amount_paid_cents: 15_000)
    paid_twice = Order.create!(total_cents: 3_000, amount_paid_cents: 5_000)
    PaymentEvent.insert_all!([
      { event_id: "evt_a", order_id: paid_three_times.id, amount_cents: 5_000 },
      { event_id: "evt_a", order_id: paid_three_times.id, amount_cents: 5_000 },
      { event_id: "evt_a", order_id: paid_three_times.id, amount_cents: 5_000 },
      { event_id: "evt_b", order_id: paid_twice.id, amount_cents: 2_000 },
      { event_id: "evt_b", order_id: paid_twice.id, amount_cents: 2_000 },
      { event_id: "evt_c", order_id: paid_twice.id, amount_cents: 1_000 }
    ])

    assert_raises(ActiveRecord::RecordNotUnique) { migrate(:up) }
    assert_equal :invalid, index_state(UNIQUE), "a failed concurrent build leaves an invalid index"
    assert_equal :valid, index_state(PLAIN), "the old index stays until the new one is built"

    assert_equal [["evt_a", 3], ["evt_b", 2]], run_sql("find_duplicates.sql").rows

    Order.update_all(updated_at: 1.day.ago)
    # psql may run in any time zone; Rails stores UTC.
    begin
      ActiveRecord::Base.connection.execute("SET TIME ZONE 'Asia/Tokyo'")
      run_sql("remove_duplicates.sql")
    ensure
      ActiveRecord::Base.connection.execute("SET TIME ZONE 'UTC'")
    end

    assert_empty run_sql("find_duplicates.sql").rows
    assert_equal 5_000, paid_three_times.reload.amount_paid_cents
    assert_equal 3_000, paid_twice.reload.amount_paid_cents
    assert_in_delta Time.current, paid_twice.updated_at, 60, "the correction must show in updated_at"
    assert_equal %w[evt_a evt_b evt_c], PaymentEvent.order(:event_id).pluck(:event_id)

    migrate(:up)

    assert_equal :valid, index_state(UNIQUE)
    assert_equal :missing, index_state(PLAIN)
    assert_raises(ActiveRecord::RecordNotUnique) do
      PaymentEvent.insert_all!([{ event_id: "evt_a", order_id: paid_twice.id, amount_cents: 1 }])
    end
  end

  test "the migration can be rolled back, and running either direction twice is harmless" do
    2.times { migrate(:up) }
    assert_equal :valid, index_state(UNIQUE)
    assert_equal :missing, index_state(PLAIN)

    2.times { migrate(:down) }
    assert_equal :missing, index_state(UNIQUE)
    assert_equal :valid, index_state(PLAIN)
  end

  private

  def migrate(direction)
    MakePaymentEventIdUnique.new.migrate(direction)
  end

  def run_sql(file)
    ActiveRecord::Base.connection.exec_query(Rails.root.join("db/live", file).read)
  end

  def index_state(name)
    valid = ActiveRecord::Base.connection.select_value(<<~SQL)
      SELECT indisvalid FROM pg_index
      WHERE indexrelid = to_regclass(#{ActiveRecord::Base.connection.quote(name)})
    SQL
    return :missing if valid.nil?

    valid ? :valid : :invalid
  end
end
