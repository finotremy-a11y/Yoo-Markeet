class TwilioSmsCallbacksController < ApplicationController
  allow_unauthenticated_access
  skip_after_action :verify_authorized
  skip_forgery_protection

  def create
    callback_processor.receive!(
      query_string: request.query_string,
      content_type: request.media_type,
      raw_body: request.raw_post,
      form_parameters: (request.media_type == "application/x-www-form-urlencoded" ? request.request_parameters : {}),
      signature: request.headers["X-Twilio-Signature"],
      signature_algorithm: request.headers["X-Twilio-Algorithm"]
    )
    head :ok
  rescue SmsCallbackProcessor::InvalidSignature
    head :forbidden
  rescue SmsCallbackProcessor::InvalidRequest
    head :bad_request
  rescue SmsCallbackProcessor::ConfigurationError
    head :service_unavailable
  end

  private
    def callback_processor
      twilio = Rails.application.credentials.dig(:twilio, :sms) || {}
      SmsCallbackProcessor.new(
        auth_token: twilio[:auth_token] || ENV["TWILIO_AUTH_TOKEN"],
        account_sid: twilio[:account_sid] || ENV["TWILIO_ACCOUNT_SID"],
        messaging_service_sid: twilio[:messaging_service_sid] || ENV["TWILIO_MESSAGING_SERVICE_SID"],
        public_callback_url: twilio[:public_callback_url] || ENV["TWILIO_STATUS_CALLBACK_URL"],
        hmac_key: twilio[:hmac_key] || ENV["SMS_CALLBACK_HMAC_KEY"]
      )
    end
end
