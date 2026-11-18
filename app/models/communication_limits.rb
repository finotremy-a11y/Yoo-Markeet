class CommunicationLimits
  class << self
    def subject_max_length = settings.fetch(:subject_max_length)
    def body_max_length = settings.fetch(:body_max_length)
    def messages_per_window = settings.fetch(:messages_per_window)
    def message_window_seconds = settings.fetch(:message_window_seconds)
    def phone_verification_ttl_seconds = settings.fetch(:phone_verification_ttl_seconds)
    def phone_verification_max_attempts = settings.fetch(:phone_verification_max_attempts)
    def phone_verification_requests_per_window = settings.fetch(:phone_verification_requests_per_window)
    def phone_verification_window_seconds = settings.fetch(:phone_verification_window_seconds)
    def phone_verification_requests_per_day = settings.fetch(:phone_verification_requests_per_day)
    def sms_enabled? = settings.fetch(:sms_enabled) == true
    def sms_daily_max_messages = settings.fetch(:sms_daily_max_messages)
    def sms_daily_max_cost_cents = settings.fetch(:sms_daily_max_cost_cents)
    def sms_max_cost_per_message_cents = settings.fetch(:sms_max_cost_per_message_cents)
    alias_method :subject_length, :subject_max_length
    alias_method :message_length, :body_max_length
    alias_method :message_limit, :messages_per_window
    alias_method :message_window, :message_window_seconds

    private
      def settings
        Rails.application.config_for(:communications)
      end
  end
end
