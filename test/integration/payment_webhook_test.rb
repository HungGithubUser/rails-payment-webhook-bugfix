require "test_helper"

class PaymentWebhookTest < ActionDispatch::IntegrationTest
  MAX_CENTS = PaymentWebhooksController::MAX_CENTS

  setup do
    @order = Order.create!(total_cents: 5_000)
  end

  test "the same event delivered twice gets 200 both times and credits once" do
    event = { id: "evt_1", order_id: @order.id, amount_cents: 5_000 }

    deliver event
    assert_response :ok
    assert_equal "credited", response.parsed_body["status"]

    deliver event
    assert_response :ok
    assert_equal "duplicate", response.parsed_body["status"]

    assert_equal 5_000, @order.reload.amount_paid_cents
    assert_equal 1, PaymentEvent.where(event_id: "evt_1").count
  end

  test "an amount that is not a positive whole number in range gets 422 and saves nothing" do
    [50.9, 50.0, "50", "0x10", "abc", -700, 0, MAX_CENTS + 1, 3_000_000_000, true, nil, [50], { "a" => 1 }].each do |amount|
      deliver id: "evt_1", order_id: @order.id, amount_cents: amount

      assert_response 422, "amount_cents #{amount.inspect} was accepted"
      assert_equal 0, PaymentEvent.count, "amount_cents #{amount.inspect} was saved"
      assert_equal 0, @order.reload.amount_paid_cents
    end
  end

  test "the largest amount the column can hold is accepted" do
    deliver id: "evt_1", order_id: @order.id, amount_cents: MAX_CENTS

    assert_response :ok
    assert_equal MAX_CENTS, @order.reload.amount_paid_cents
  end

  test "an event id that is not a non-empty string gets 422 and saves nothing" do
    ["", " ", 123, nil, ["evt_1"], { "a" => 1 }].each do |id|
      deliver id: id, order_id: @order.id, amount_cents: 5_000

      assert_response 422, "id #{id.inspect} was accepted"
      assert_equal 0, PaymentEvent.count, "id #{id.inspect} was saved"
      assert_equal 0, @order.reload.amount_paid_cents
    end
  end

  test "an order id that is not a positive whole number gets 422 and credits no order" do
    ["#{@order.id}abc", " #{@order.id}", @order.id + 0.5, -@order.id, 0, "", true, nil, [@order.id], { "a" => 1 }].each do |order_id|
      deliver id: "evt_1", order_id: order_id, amount_cents: 5_000

      assert_response 422, "order_id #{order_id.inspect} was accepted"
      assert_equal 0, PaymentEvent.count, "order_id #{order_id.inspect} was saved"
      assert_equal 0, @order.reload.amount_paid_cents
    end
  end

  test "an order id sent as text is accepted" do
    deliver id: "evt_1", order_id: @order.id.to_s, amount_cents: 5_000

    assert_response :ok
    assert_equal 5_000, @order.reload.amount_paid_cents
  end

  test "a payment that would push the order total out of range gets 422 and saves nothing" do
    @order.update!(amount_paid_cents: MAX_CENTS - 10)

    deliver id: "evt_1", order_id: @order.id, amount_cents: 11

    assert_response 422
    assert_equal 0, PaymentEvent.count
    assert_equal MAX_CENTS - 10, @order.reload.amount_paid_cents
  end

  test "an order that disappears during the request gets 404, and the provider's retry credits it" do
    event = { id: "evt_1", order_id: @order.id, amount_cents: 5_000 }

    with_order_hidden_from_handler { deliver event }
    assert_response :not_found
    assert_equal 0, PaymentEvent.count

    deliver event
    assert_response :ok
    assert_equal "credited", response.parsed_body["status"]
    assert_equal 5_000, @order.reload.amount_paid_cents
  end

  test "a known event id with a different amount or order gets 200, credits nothing and logs a warning" do
    other_order = Order.create!(total_cents: 5_000)
    deliver id: "evt_1", order_id: @order.id, amount_cents: 5_000

    [
      { id: "evt_1", order_id: @order.id, amount_cents: 9_999 },
      { id: "evt_1", order_id: other_order.id, amount_cents: 5_000 }
    ].each do |changed|
      warnings = capture_warnings { deliver changed }

      assert_response :ok
      assert_equal "duplicate", response.parsed_body["status"]
      assert_match(/"evt_1" arrived again with different content/, warnings)
    end

    assert_equal 5_000, @order.reload.amount_paid_cents
    assert_equal 0, other_order.reload.amount_paid_cents
    assert_equal 1, PaymentEvent.count
  end

  test "an exact repeat of an event logs no warning" do
    event = { id: "evt_1", order_id: @order.id, amount_cents: 5_000 }
    deliver event

    warnings = capture_warnings { deliver event }

    assert_response :ok
    assert_empty warnings
  end

  private

  def deliver(event)
    post "/webhooks/payments", params: event, as: :json
  end

  # The controller finds the order, and the handler that it calls does not.
  def with_order_hidden_from_handler
    original = Payments.method(:handler)
    others = Order.where.not(id: @order.id)
    hiding = Class.new(Payments.handler) { define_method(:call) { others.scoping { super() } } }
    Payments.define_singleton_method(:handler) { hiding }
    yield
  ensure
    Payments.define_singleton_method(:handler, original)
  end

  # What the app logs at warning level or above while the block runs.
  def capture_warnings
    output = StringIO.new
    extra = ActiveSupport::Logger.new(output, level: :warn)
    Rails.logger.broadcast_to(extra)
    yield
    output.string
  ensure
    Rails.logger.stop_broadcasting_to(extra)
  end
end
