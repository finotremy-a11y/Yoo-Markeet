module FilteredMailPayload
  extend ActiveSupport::Concern

  class_methods do
    private
      # Rails logs the encoded body from this delivery instrumentation payload at debug level.
      def set_payload_for_mail(payload, mail)
        super
        payload[:mail] = "[FILTERED]"
      end
  end
end
