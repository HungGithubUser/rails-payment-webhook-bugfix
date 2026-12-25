# Receives "payment succeeded" events from a payment provider.
# Providers deliver at least once, so the same event can arrive twice.
# (Signature checking is left out to keep the example small.)
class PaymentWebhooksController < ApplicationController
  # payment_events.amount_cents and orders.amount_paid_cents are 4-byte
  # integer columns.
  MAX_CENTS = 2_147_483_647

  def create
    event_id = params[:id]
    amount_cents = params[:amount_cents]
    order_id = params[:order_id]

    # Checked by type, not converted: Integer("0x10") is 16 and 50.9 would
    # be cut to 50. A wrong amount must never become a different amount.
    return reject("id must be a non-empty string") unless event_id.is_a?(String) && event_id.present?
    unless amount_cents.is_a?(Integer) && amount_cents.between?(1, MAX_CENTS)
      return reject("amount_cents must be a whole number from 1 to #{MAX_CENTS}")
    end

    # Text is fine here ("12"), but Order.find("12abc") and Order.find(12.9)
    # would both find order 12.
    unless order_id.to_s.match?(/\A[1-9]\d*\z/)
      return reject("order_id must be a positive whole number")
    end

    order = Order.find(order_id)
    handler = Payments.handler.new(event_id: event_id, order: order, amount_cents: amount_cents)

    begin
      result = handler.call
    rescue ActiveRecord::RangeError
      # The amount fits, but the order total would not. The database refused
      # the UPDATE and the transaction rolled back, so nothing is saved.
      logger.error("Payment event #{event_id.inspect} not applied: the total of order #{order.id} would go out of range")
      return reject("the order total would go out of range")
    end

    warn_if_different(event_id, order, amount_cents) if result == :duplicate

    # A duplicate is answered with 200 as well: the event has been handled,
    # and any other answer makes the provider send it again.
    render json: { status: result }
  end

  private

  def reject(message)
    render json: { error: message }, status: 422
  end

  # The id is known but the content is not what was stored. The event was
  # handled once, so the answer stays 200 and nothing is credited, but
  # somebody should look at it.
  def warn_if_different(event_id, order, amount_cents)
    stored = PaymentEvent.find_by(event_id: event_id)
    return if stored.nil? || (stored.order_id == order.id && stored.amount_cents == amount_cents)

    logger.warn(
      "Payment event #{event_id.inspect} arrived again with different content: " \
      "stored order #{stored.order_id} amount #{stored.amount_cents}, " \
      "received order #{order.id} amount #{amount_cents}. Nothing was credited."
    )
  end
end
