require "test_helper"
require "support/simultaneous_deliveries"
require Rails.root.join("db/migrate/20260101000002_make_payment_event_id_unique")

# Why the index goes live before the new handler, and not after it.
# Both tests name their handler, so PAYMENT_HANDLER does not matter here.
class DeployOrderTest < ActiveSupport::TestCase
  include SimultaneousDeliveries

  # CREATE INDEX CONCURRENTLY cannot run inside a transaction.
  self.use_transactional_tests = false

  UNIQUE = MakePaymentEventIdUnique::UNIQUE

  # The old handler, with the error a web server would answer with a 500.
  class OldHandler < Payments::CreditOrderBuggy
    def call
      super
    rescue ActiveRecord::RecordNotUnique
      :refused
    end
  end

  setup do
    @verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    @started_with_fix = ActiveRecord::Base.connection.index_name_exists?(:payment_events, UNIQUE)
    @order = Order.create!(total_cents: 5_000)
  end

  teardown do
    PaymentEvent.delete_all
    Order.delete_all
    migrate(@started_with_fix ? :up : :down) # leave the schema as it was found
    ActiveRecord::Migration.verbose = @verbose
  end

  test "index first: the old handler credits once, and the refused delivery is a duplicate when it comes back" do
    migrate(:up)

    results = deliver_at_the_same_moment(event, event, handler: OldHandler)

    assert_equal [:credited, :refused], results.sort
    assert_equal 5_000, @order.reload.amount_paid_cents
    assert_equal 1, PaymentEvent.count

    assert_equal :duplicate, OldHandler.new(**event).call
    assert_equal 5_000, @order.reload.amount_paid_cents
  end

  test "handler first: without the index the new handler fails and credits nothing" do
    migrate(:down)

    error = assert_raises(ArgumentError) { Payments::CreditOrder.new(**event).call }

    assert_match(/No unique index found for event_id/, error.message)
    assert_equal 0, @order.reload.amount_paid_cents
    assert_equal 0, PaymentEvent.count
  end

  private

  def event = { event_id: "evt_1", order: @order, amount_cents: 5_000 }

  # Active Record remembers the indexes of a table. A real deploy starts new
  # processes; this test has to make it forget.
  def migrate(direction)
    MakePaymentEventIdUnique.new.migrate(direction)
    ActiveRecord::Base.schema_cache.clear!
  end
end
