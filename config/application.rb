require_relative "boot"

require "rails"
require "active_record/railtie"
require "action_controller/railtie"
require "rails/test_unit/railtie"

Bundler.require(*Rails.groups)

module BugfixExample
  class Application < Rails::Application
    config.load_defaults 8.1
    config.api_only = true
    config.eager_load = false

    # Dummy value: this app only ever runs its tests.
    config.secret_key_base = "dummy-secret-for-tests-only-not-a-real-key"

    # The test database is built from the migrations by bin/test,
    # so there is no schema.rb to dump or to compare against.
    config.active_record.dump_schema_after_migration = false
    config.active_record.maintain_test_schema = false

    # "fixed" or "buggy": which version of the webhook handler runs.
    config.x.payment_handler = ENV.fetch("PAYMENT_HANDLER", "fixed")
  end
end
