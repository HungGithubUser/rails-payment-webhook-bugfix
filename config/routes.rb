Rails.application.routes.draw do
  post "/webhooks/payments", to: "payment_webhooks#create"
end
