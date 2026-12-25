module Payments
  # AFTER the fix.
  #
  # There is no separate check any more. The event row is inserted first and
  # the unique index on payment_events.event_id decides who wins:
  #
  #   INSERT ... ON CONFLICT (event_id) DO NOTHING
  #
  # A second delivery at the same moment waits on that insert until the first
  # transaction ends. If the first one committed, the second inserts nothing
  # and reports a duplicate. If the first one rolled back, the second goes on
  # and credits the order itself.
  #
  # That "wait, then decide" is how PostgreSQL behaves at READ COMMITTED, its
  # default isolation level, and this handler relies on it: the waiting insert
  # (and the waiting UPDATE of the order) carries on with the row as the other
  # transaction left it. At REPEATABLE READ or SERIALIZABLE the order is still
  # never credited twice, but the waiting transaction fails with a
  # serialization error and saves nothing, also for two different events on
  # one order, so the request would have to be retried.
  #
  # The event row and the credit are in one transaction: both are saved or
  # neither is, so a delivery that failed halfway can simply be retried.
  class CreditOrder
    def initialize(event_id:, order:, amount_cents:)
      @event_id = event_id
      @order = order
      @amount_cents = amount_cents
    end

    def call
      ActiveRecord::Base.transaction do
        next :duplicate unless record_event

        credit_order
        :credited
      end
    end

    private

    # True when this call inserted the row, false when it already existed.
    def record_event
      inserted = PaymentEvent.insert(
        { event_id: @event_id, order_id: @order.id, amount_cents: @amount_cents },
        unique_by: :event_id
      )
      inserted.rows.any?
    end

    # One atomic UPDATE, so two payments for the same order cannot overwrite
    # each other's total. update_all does not touch updated_at by itself.
    #
    # Order.where also applies a default_scope, such as the one of a soft-delete
    # gem. An order that was hidden after the request loaded it matches no row,
    # although it still exists and the foreign key is satisfied.
    def credit_order
      rows = Order.where(id: @order.id)
                  .update_all(["amount_paid_cents = amount_paid_cents + ?, updated_at = ?", @amount_cents, Time.current])
      # Nothing credited: undo the event row too, or the payment is lost.
      raise ActiveRecord::RecordNotFound, "order #{@order.id} not found" if rows.zero?
    end
  end
end
