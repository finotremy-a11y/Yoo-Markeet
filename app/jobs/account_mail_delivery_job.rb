# Sends one AccountMailDelivery row. The claim (pending -> sending) is committed before the send
# transaction, so a crash after emission leaves a durable "sending" row that later becomes "unknown".
class AccountMailDeliveryJob < ApplicationJob
  queue_as :account_mail

  def perform(delivery_id)
    AccountMailDelivery.transport_guard!
    AccountMailDelivery.uncached do
      attempt = claim(delivery_id)
      deliver(delivery_id, attempt) if attempt
    end
  end

  private
    def claim(delivery_id)
      AccountMailDelivery.transaction do
        delivery = AccountMailDelivery.lock.find_by(id: delivery_id)
        next unless delivery&.status == "pending"

        AccountMailDelivery.recipient_guard!(delivery.recipient)
        delivery.update!(status: "sending", attempts: delivery.attempts + 1, attempted_at: Time.current, next_attempt_at: nil)
        delivery.attempts
      end
    end

    def deliver(delivery_id, attempt)
      outcome = nil
      AccountMailDelivery.transaction do
        user_id = AccountMailDelivery.where(id: delivery_id).pick(:user_id)
        # The user lock is held during emission so concurrent account changes wait for the outcome.
        user = User.lock.find(user_id)
        delivery = AccountMailDelivery.lock.find(delivery_id)
        next unless delivery.status == "sending" && delivery.attempts == attempt

        outcome = deliver_locked(delivery, user)
      end
      raise_for(outcome, delivery_id)
    end

    def deliver_locked(delivery, user)
      begin
        reason = delivery.suppression_reason(user)
      rescue StandardError => error
        return finish(delivery, "failed", "revalidation_error:#{error.class.name}", error)
      end
      return finish(delivery, "suppressed", reason) if reason

      # A disabled transport is never treated as a success, even before any emission.
      return transport_disabled(delivery) unless AccountMailDelivery.transport_available?

      begin
        mail_delivery = delivery.mail_delivery(user)
        message = mail_delivery.message
      rescue StandardError => error
        return finish(delivery, "failed", "render_error:#{error.class.name}", error)
      end
      unless single_synthetic_recipient?(message, delivery.recipient)
        return finish(delivery, "failed", "recipient_mismatch", AccountMailDelivery::TransportUnavailable.new)
      end
      return transport_disabled(delivery) unless test_transport_armed?(message)

      begin
        mail_delivery.deliver_now
      rescue StandardError => error
        # The transport may have accepted the message before failing: never retried automatically.
        return finish(delivery, "unknown", "transport_error:#{error.class.name}", error)
      end
      # An interceptor may disable delivery silently: only a message recorded by the test transport counts.
      return finish(delivery, "unknown", "delivery_unconfirmed", AccountMailDelivery::DeliveryUncertain.new) unless
        message.perform_deliveries && ActionMailer::Base.deliveries.any? { |delivered| delivered.equal?(message) }

      finish(delivery, "sent", nil)
    end

    def test_transport_armed?(message)
      message.perform_deliveries == true && message.raise_delivery_errors == true &&
        message.delivery_method.instance_of?(Mail::TestMailer)
    end

    def transport_disabled(delivery)
      finish(delivery, "unknown", "transport_disabled", AccountMailDelivery::TransportUnavailable.new)
    end

    def single_synthetic_recipient?(message, recipient)
      message.to == [ recipient ] && message.cc.blank? && message.bcc.blank? &&
        AccountMailDelivery.synthetic_address?(recipient)
    end

    def finish(delivery, status, code, error = nil)
      delivery.update!(status:, last_error_code: code&.first(100))
      [ status, error ]
    end

    def raise_for(outcome, delivery_id)
      status, error = outcome
      case status
      when "unknown"
        raise AccountMailDelivery::DeliveryUncertain, "Account mail delivery #{delivery_id} outcome is unknown (#{error.class.name})"
      when "failed"
        raise AccountMailDelivery::DeliveryFailed, "Account mail delivery #{delivery_id} failed (#{error.class.name})"
      end
    end
end
