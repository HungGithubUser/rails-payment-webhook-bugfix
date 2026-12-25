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
    ActiveRecord::Base.connection.drop_table(:extra_credits, if_exists: true)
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
      run_sql("list_extra_credits.sql")
      run_sql("take_off_extra_credits.sql")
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

  test "the check shows a corrected order, and take_off = false leaves its total alone" do
    wrong = Order.create!(total_cents: 5_000, amount_paid_cents: 10_000)
    corrected_by_hand = Order.create!(total_cents: 5_000, amount_paid_cents: 5_000)
    [wrong, corrected_by_hand].each do |order|
      PaymentEvent.insert_all!([{ event_id: "evt_#{order.id}", order_id: order.id, amount_cents: 5_000 }] * 2)
    end

    run_sql("list_extra_credits.sql")
    assert_equal [10_000, 5_000], Order.order(:id).pluck(:amount_paid_cents), "the list must not change an order"
    assert_equal [
      [wrong.id, 5_000, 10_000, 5_000, 5_000],
      [corrected_by_hand.id, 5_000, 5_000, 0, 5_000]
    ], run_sql("check_extra_credits.sql").rows

    ActiveRecord::Base.connection.execute("UPDATE extra_credits SET take_off = false WHERE order_id = #{corrected_by_hand.id}")
    assert_equal [[wrong.id, 5_000, 5_000]], run_sql("take_off_extra_credits.sql").rows
    assert_empty run_sql("take_off_extra_credits.sql").rows, "a second run must change nothing"

    assert_equal [5_000, 5_000], Order.order(:id).pluck(:amount_paid_cents)
    assert_empty run_sql("find_duplicates.sql").rows
  end

  test "one event that paid two orders is not listed as a copy" do
    orders = Array.new(2) { Order.create!(total_cents: 5_000, amount_paid_cents: 5_000) }
    PaymentEvent.insert_all!(orders.map { |order| { event_id: "evt_a", order_id: order.id, amount_cents: 5_000 } })

    run_sql("list_extra_credits.sql")
    assert_empty run_sql("take_off_extra_credits.sql").rows

    assert_equal 2, PaymentEvent.count
    assert_equal [5_000, 5_000], Order.pluck(:amount_paid_cents)
  end

  test "payments with an empty event id are not listed as copies" do
    order = Order.create!(total_cents: 10_000, amount_paid_cents: 20_000)
    PaymentEvent.insert_all!(["", "", "  ", "  "].map { |id| { event_id: id, order_id: order.id, amount_cents: 5_000 } })

    run_sql("list_extra_credits.sql")
    run_sql("take_off_extra_credits.sql")

    assert_equal 4, PaymentEvent.count, "a real payment was deleted"
    assert_equal 20_000, order.reload.amount_paid_cents
  end

  # This table has no such columns. Yours may have them.
  { "provider" => %w[one two], "currency" => %w[EUR USD], "capture_number" => ["1", nil] }.each do |column, values|
    test "a payment with another #{column} is not listed as a copy, and a real copy still is" do
      order = Order.create!(total_cents: 10_000, amount_paid_cents: 15_000)
      connection = ActiveRecord::Base.connection
      connection.execute("ALTER TABLE payment_events ADD COLUMN #{column} text")
      [values[0], values[1], values[1]].each do |value|
        connection.execute(<<~SQL)
          INSERT INTO payment_events (event_id, order_id, amount_cents, #{column}, created_at, updated_at)
          VALUES ('evt_a', #{order.id}, 5000, #{connection.quote(value)}, clock_timestamp(), clock_timestamp())
        SQL
      end

      run_sql("list_extra_credits.sql")
      run_sql("take_off_extra_credits.sql")

      assert_equal values, connection.select_values("SELECT #{column} FROM payment_events ORDER BY id"), "payments left"
      assert_equal 10_000, order.reload.amount_paid_cents
    ensure
      connection.execute("ALTER TABLE payment_events DROP COLUMN IF EXISTS #{column}")
    end
  end

  # The limit of the repair: nothing in this table tells these two apart.
  test "two real payments with one event id look like a copy, the check is silent, and taking the row off the list saves it" do
    order = Order.create!(total_cents: 10_000, amount_paid_cents: 10_000)
    PaymentEvent.insert_all!([{ event_id: "order_7", order_id: order.id, amount_cents: 5_000 }] * 2)

    run_sql("list_extra_credits.sql")
    assert_equal [[order.id, 10_000, 10_000, 5_000, 5_000]], run_sql("check_extra_credits.sql").rows

    real_payment = PaymentEvent.maximum(:id)
    ActiveRecord::Base.connection.execute("DELETE FROM extra_credits WHERE payment_event_id = #{real_payment}")
    assert_empty run_sql("take_off_extra_credits.sql").rows

    assert_equal 2, PaymentEvent.count
    assert_equal 10_000, order.reload.amount_paid_cents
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
