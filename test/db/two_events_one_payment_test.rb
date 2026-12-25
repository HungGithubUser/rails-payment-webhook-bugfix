require "test_helper"
require "support/simultaneous_deliveries"
require Rails.root.join("db/migrate/20260101000002_make_payment_event_id_unique")

# A provider can send two events with different ids for one payment. The index
# on event_id does not stop those. A second unique index, on the payment id,
# does, but only if the insert leaves out unique_by.
#
# The app itself has no payment id: these tests add the column and the index
# and take them away again. PAYMENT_HANDLER does not matter here.
class TwoEventsOnePaymentTest < ActiveSupport::TestCase
  include SimultaneousDeliveries

  # Real commits on real connections, and an index built CONCURRENTLY.
  self.use_transactional_tests = false

  # Skips a row that any unique index refuses.
  class OncePerPayment < Payments::CreditOrder
    def initialize(payment_id:, **rest)
      super(**rest)
      @payment_id = payment_id
    end

    private

    def record_event
      PaymentEvent.insert(row).rows.any?
    end

    def row
      { event_id: @event_id, payment_id: @payment_id, order_id: @order.id, amount_cents: @amount_cents }
    end
  end

  # Skips only a row that the index on event_id refuses.
  class WithUniqueBy < OncePerPayment
    private

    def record_event
      PaymentEvent.insert(row, unique_by: :event_id).rows.any?
    end
  end

  setup do
    @verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    @started_with_fix = connection.index_name_exists?(:payment_events, MakePaymentEventIdUnique::UNIQUE)
    MakePaymentEventIdUnique.new.migrate(:up)
    connection.add_column :payment_events, :payment_id, :string, null: false
    connection.add_index :payment_events, :payment_id, unique: true
    forget_schema
    @order = Order.create!(total_cents: 5_000)
  end

  teardown do
    PaymentEvent.delete_all
    Order.delete_all
    connection.remove_column :payment_events, :payment_id # its index goes with it
    MakePaymentEventIdUnique.new.migrate(:down) unless @started_with_fix
    forget_schema
    ActiveRecord::Migration.verbose = @verbose
  end

  test "without unique_by, two events for one payment at the same moment credit once" do
    results = deliver_at_the_same_moment(event("evt_1"), event("evt_2"), handler: OncePerPayment)

    assert_equal [:credited, :duplicate], results.sort
    assert_equal 5_000, @order.reload.amount_paid_cents
    assert_equal 1, PaymentEvent.count
  end

  test "without unique_by, a copy of the same event is still a duplicate" do
    assert_equal :credited, OncePerPayment.new(**event("evt_1")).call
    assert_equal :duplicate, OncePerPayment.new(**event("evt_1")).call

    assert_equal 5_000, @order.reload.amount_paid_cents
  end

  test "with unique_by, the second event fails every time it is sent" do
    assert_equal :credited, WithUniqueBy.new(**event("evt_1")).call

    2.times do
      assert_raises(ActiveRecord::RecordNotUnique) { WithUniqueBy.new(**event("evt_2")).call }
    end

    assert_equal 5_000, @order.reload.amount_paid_cents
    assert_equal 1, PaymentEvent.count
  end

  # The price of leaving out unique_by: nothing complains about a missing index.
  test "without unique_by, a missing index gives no error and the payment is credited twice" do
    connection.remove_index :payment_events, :payment_id
    forget_schema

    assert_equal :credited, OncePerPayment.new(**event("evt_1")).call
    assert_equal :credited, OncePerPayment.new(**event("evt_2")).call

    assert_equal 10_000, @order.reload.amount_paid_cents
  end

  private

  def connection = ActiveRecord::Base.connection

  def event(event_id)
    { event_id: event_id, payment_id: "pay_1", order: @order, amount_cents: 5_000 }
  end

  # Active Record remembers the columns and indexes of a table.
  def forget_schema
    ActiveRecord::Base.schema_cache.clear!
    PaymentEvent.reset_column_information
  end
end
