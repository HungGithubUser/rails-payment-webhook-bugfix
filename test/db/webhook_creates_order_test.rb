require "test_helper"
require "support/simultaneous_deliveries"
require Rails.root.join("db/migrate/20260101000002_make_payment_event_id_unique")

# Some shops create the order in the webhook itself. Then each copy of the
# event can make its own order, unless the event is inserted first.
#
# In this app the order always exists already, so the handlers are here and not
# in app/. They need payment_events.order_id to allow NULL: when the event is
# inserted there is no order yet. PAYMENT_HANDLER does not matter here.
class WebhookCreatesOrderTest < ActiveSupport::TestCase
  include SimultaneousDeliveries

  # Real commits on real connections, and an index built CONCURRENTLY.
  self.use_transactional_tests = false

  EVENT_AND_ORDER = "index_payment_events_on_event_id_and_order_id"

  # The event first; the order only if the insert added a row.
  class EventFirst
    def initialize(event_id:, amount_cents:)
      @event_id = event_id
      @amount_cents = amount_cents
    end

    def call
      ActiveRecord::Base.transaction do
        inserted = PaymentEvent.insert({ event_id: @event_id, amount_cents: @amount_cents }, unique_by: :event_id)
        next :duplicate if inserted.rows.empty?

        order = Order.create!(total_cents: @amount_cents, amount_paid_cents: @amount_cents)
        PaymentEvent.where(event_id: @event_id).update_all(order_id: order.id)
        :created
      end
    end
  end

  # The order first, with an index on event and order together. Each copy
  # brings a new order id, so that index never refuses anything.
  class OrderFirst < EventFirst
    def call
      ActiveRecord::Base.transaction do
        order = Order.create!(total_cents: @amount_cents, amount_paid_cents: @amount_cents)
        inserted = PaymentEvent.insert(
          { event_id: @event_id, order_id: order.id, amount_cents: @amount_cents },
          unique_by: [:event_id, :order_id]
        )
        raise ActiveRecord::Rollback if inserted.rows.empty?

        :created
      end
    end
  end

  setup do
    @verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    @started_with_fix = connection.index_name_exists?(:payment_events, MakePaymentEventIdUnique::UNIQUE)
    MakePaymentEventIdUnique.new.migrate(:up)
    connection.change_column_null :payment_events, :order_id, true
    forget_schema
  end

  teardown do
    PaymentEvent.delete_all
    Order.delete_all
    connection.remove_index :payment_events, name: EVENT_AND_ORDER, if_exists: true
    connection.change_column_null :payment_events, :order_id, false
    # Leave the schema as it was found; "up" also restores an index that a test dropped.
    MakePaymentEventIdUnique.new.migrate(@started_with_fix ? :up : :down)
    forget_schema
    ActiveRecord::Migration.verbose = @verbose
  end

  test "event first: two copies at the same moment make one order" do
    results = deliver_at_the_same_moment(event, event, handler: EventFirst)

    assert_equal 1, Order.count, "each copy made its own order"
    assert_equal [:created, :duplicate], results.sort
    assert_equal [Order.sole.id], PaymentEvent.pluck(:order_id)
  end

  test "event first: a copy that arrives later makes no order" do
    assert_equal :created, EventFirst.new(**event).call
    assert_equal :duplicate, EventFirst.new(**event).call

    assert_equal 1, Order.count
  end

  test "order first, index on event and order together: every copy makes its own order" do
    connection.remove_index :payment_events, name: MakePaymentEventIdUnique::UNIQUE
    connection.add_index :payment_events, [:event_id, :order_id], unique: true, name: EVENT_AND_ORDER
    forget_schema

    assert_equal :created, OrderFirst.new(**event).call
    assert_equal :created, OrderFirst.new(**event).call

    assert_equal 2, Order.count
  end

  private

  def connection = ActiveRecord::Base.connection

  def event = { event_id: "evt_1", amount_cents: 5_000 }

  # Active Record remembers the columns and indexes of a table.
  def forget_schema
    ActiveRecord::Base.schema_cache.clear!
    PaymentEvent.reset_column_information
  end
end
