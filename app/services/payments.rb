module Payments
  HANDLERS = {
    "fixed" => "Payments::CreditOrder",
    "buggy" => "Payments::CreditOrderBuggy"
  }.freeze

  # Both versions stay in the code so the same tests can run against each.
  def self.handler
    HANDLERS.fetch(Rails.configuration.x.payment_handler).constantize
  end
end
