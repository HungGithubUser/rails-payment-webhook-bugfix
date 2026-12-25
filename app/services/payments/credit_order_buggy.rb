module Payments
  # BEFORE the fix. Kept so the tests can show the bug.
  #
  # "Have we seen this event?" and "record it" are two separate steps.
  # Two deliveries of the same event can both get "no" before either has
  # recorded it, and then both credit the order.
  class CreditOrderBuggy
    def initialize(event_id:, order:, amount_cents:)
      @event_id = event_id
      @order = order
      @amount_cents = amount_cents
    end

    def call
      return :duplicate if PaymentEvent.exists?(event_id: @event_id) # check ...

      ActiveRecord::Base.transaction do
        PaymentEvent.create!(event_id: @event_id, order: @order, amount_cents: @amount_cents) # ... then act
        credit_order
      end
      :credited
    end

    private

    # One atomic UPDATE, so two payments for the same order cannot overwrite
    # each other's total. update_all does not touch updated_at by itself.
    # Same code as in CreditOrder: the two differ only in how they spot a duplicate.
    def credit_order
      rows = Order.where(id: @order.id)
                  .update_all(["amount_paid_cents = amount_paid_cents + ?, updated_at = ?", @amount_cents, Time.current])
      # Nothing credited: undo the event row too, or the payment is lost.
      raise ActiveRecord::RecordNotFound, "order #{@order.id} not found" if rows.zero?
    end
  end
end
