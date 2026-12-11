require_relative "boot"

require "rails/all"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module YooMarkeet
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    config.i18n.default_locale = :fr
    config.x.order_checkout_enabled = ENV["ORDER_CHECKOUT_ENABLED"] == "1"
    config.x.fiscal_confirmation_enabled = false
    config.x.product_category_management_enabled = false
    config.x.product_import_preview_enabled = false
    config.x.product_code_correction_enabled = false
    config.x.seller_order_export_enabled = false
    config.x.seller_professional_customer_export_enabled = false
    config.x.seller_export_async_admission_enabled = false
    config.x.seller_export_async_worker_enabled = false
    config.x.seller_indicator_export_enabled = false
    config.x.private_export_cleanup_enabled = false
    config.x.private_export_diagnostic_enabled = false
    config.x.account_mail_outbox_enabled = false
    support_email = ENV["ORDER_SUPPORT_EMAIL"].presence
    if support_email && (!URI::MailTo::EMAIL_REGEXP.match?(support_email) || support_email.match?(/[\r\n]/))
      raise "ORDER_SUPPORT_EMAIL must be a valid email address"
    end
    config.x.order_support_email = support_email
    config.active_storage.draw_routes = false
    config.log_tags = [ :request_id ]

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")
  end
end
