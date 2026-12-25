require "test_helper"
require "support/simultaneous_deliveries"

# Runs against Payments::CreditOrder, or against Payments::CreditOrderBuggy
# when PAYMENT_HANDLER=buggy.
class CreditOrderTest < ActiveSupport::TestCase
  include SimultaneousDeliveries

  # Real commits on real connections: a test wrapped in one transaction
  # cannot show what two connections do to each other.
  self.use_transactional_tests = false

  setup do
    @order = Order.create!(total_cents: 5_000)
  end

  teardown do
    PaymentEvent.delete_all
    Order.delete_all
  end

  test "one delivery credits the order" do
    assert_equal :credited, deliver("evt_1")

    assert_equal 5_000, @order.reload.amount_paid_cents
    assert_equal 1, PaymentEvent.count
  end

  # update_all leaves updated_at alone unless told otherwise, and caches and
  # syncs that look at it would then miss the payment.
  test "a credit changes the order's updated_at, a duplicate does not" do
    @order.update_columns(updated_at: 1.day.ago)

    deliver("evt_1")
    credited_at = @order.reload.updated_at
    assert_in_delta Time.current, credited_at, 60

    deliver("evt_1")
    assert_equal credited_at, @order.reload.updated_at
  end

  test "the same event delivered again later is a duplicate" do
    assert_equal :credited, deliver("evt_1")
    assert_equal :duplicate, deliver("evt_1")

    assert_equal 5_000, @order.reload.amount_paid_cents
    assert_equal 1, PaymentEvent.count
  end

  test "the same event delivered twice at the same moment credits once" do
    results = deliver_at_the_same_moment(event("evt_1"), event("evt_1"))

    assert_equal 5_000, @order.reload.amount_paid_cents, "order was credited twice"
    assert_equal 1, PaymentEvent.count
    assert_equal [:credited, :duplicate], results.sort
  end

  test "two different events for one order at the same moment both count" do
    results = deliver_at_the_same_moment(
      event("evt_1", amount_cents: 2_000),
      event("evt_2", amount_cents: 3_000)
    )

    assert_equal [:credited, :credited], results
    assert_equal 5_000, @order.reload.amount_paid_cents
    assert_equal 2, PaymentEvent.count
  end

  test "a failure halfway saves nothing, so the retry still credits the order" do
    assert_raises(RuntimeError) { handler_that_fails_while_crediting.new(**event("evt_1")).call }

    assert_equal 0, @order.reload.amount_paid_cents
    assert_equal 0, PaymentEvent.count, "the event was recorded although the credit failed"

    assert_equal :credited, deliver("evt_1")
    assert_equal 5_000, @order.reload.amount_paid_cents
    assert_equal 1, PaymentEvent.count
  end

  # Order.where applies a default_scope as well. Here a scope hides the order,
  # as a soft-delete gem would, after the request has already loaded it.
  test "an order that can no longer be found saves nothing, so the retry still credits it" do
    Order.where.not(id: @order.id).scoping do
      assert_raises(ActiveRecord::RecordNotFound) { deliver("evt_1") }
    end

    assert_equal 0, PaymentEvent.count, "the event was recorded although no order was credited"

    assert_equal :credited, deliver("evt_1")
    assert_equal 5_000, @order.reload.amount_paid_cents
    assert_equal 1, PaymentEvent.count
  end

  private

  def handler = Payments.handler

  def event(event_id, amount_cents: 5_000)
    { event_id: event_id, order: @order, amount_cents: amount_cents }
  end

  def deliver(event_id)
    handler.new(**event(event_id)).call
  end

  def handler_that_fails_while_crediting
    Class.new(handler) do
      private

      def credit_order
        super
        raise "connection lost"
      end
    end
  end
end
