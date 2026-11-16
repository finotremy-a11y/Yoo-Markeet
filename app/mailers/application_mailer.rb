class ApplicationMailer < ActionMailer::Base
  default from: -> { ENV.fetch("MAILER_FROM") { Rails.env.production? ? raise("MAILER_FROM must be configured in production") : "no-reply@yoomarkeet.test" } }
  layout "mailer"

  private
    def required_mail(**options)
      message = mail(**options)
      raise "Required mail delivery is disabled" unless message.perform_deliveries

      message.raise_delivery_errors = true
      message
    end
end
