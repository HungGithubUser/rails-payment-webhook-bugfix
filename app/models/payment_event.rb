# One row per webhook event that has been applied to an order.
class PaymentEvent < ApplicationRecord
  belongs_to :order

  # Gives a readable error, but guarantees nothing: it is a SELECT followed
  # by an INSERT, and two requests can both run the SELECT first.
  validates :event_id, presence: true, uniqueness: true
end
