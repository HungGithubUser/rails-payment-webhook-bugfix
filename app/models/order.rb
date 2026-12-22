class Order < ApplicationRecord
  has_many :payment_events
end
