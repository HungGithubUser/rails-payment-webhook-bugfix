require "test_helper"

# Runs against Payments::CreditOrder, or against Payments::CreditOrderBuggy
# when PAYMENT_HANDLER=buggy.
class CreditOrderTest < ActiveSupport::TestCase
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

  # One thread per event, each with its own database connection. Every thread
  # is stopped just before its INSERT into payment_events and all are released
  # together, so the outcome does not depend on lucky timing: by then each
  # has already done every check it is going to do.
  def deliver_at_the_same_moment(*events)
    gate = InsertGate.new(parties: events.size)
    subscription = ActiveSupport::Notifications.subscribe("sql.active_record", gate)

    results = events.map { |attrs|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          gate.hold_this_thread
          handler.new(**attrs).call
        end
      end
    }.map(&:value)

    assert_equal events.size, gate.released, "the deliveries did not overlap, so this test proved nothing"
    results
  ensure
    ActiveSupport::Notifications.unsubscribe(subscription)
  end

  # Listens to the SQL that Active Record is about to send. A thread that
  # asked to be held waits at its first INSERT into payment_events until the
  # other thread is there too.
  class InsertGate
    WAIT_SECONDS = 10

    def initialize(parties:)
      @barrier = Concurrent::CyclicBarrier.new(parties)
      @released = Concurrent::AtomicFixnum.new(0)
    end

    # How many threads were held at their INSERT and let go together.
    def released = @released.value

    def hold_this_thread
      Thread.current[:hold_at_insert] = true
    end

    def start(_name, _id, payload)
      return unless Thread.current[:hold_at_insert]
      return unless payload[:sql].match?(/\AINSERT INTO "payment_events"/)

      Thread.current[:hold_at_insert] = false
      @barrier.wait(WAIT_SECONDS) or raise "the other delivery never reached its INSERT"
      @released.increment
    end

    def finish(_name, _id, _payload); end
  end
end
