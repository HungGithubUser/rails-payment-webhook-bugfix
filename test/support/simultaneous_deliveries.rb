# Makes webhook deliveries overlap on purpose.
module SimultaneousDeliveries
  # One thread per event, each with its own database connection. Every thread
  # is stopped just before its INSERT into payment_events and all are released
  # together, so the outcome does not depend on lucky timing: by then each
  # has already done every check it is going to do.
  def deliver_at_the_same_moment(*events, handler: Payments.handler)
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
