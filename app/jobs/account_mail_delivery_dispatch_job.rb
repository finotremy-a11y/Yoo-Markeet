# Relay for AccountMailDelivery rows. Callers enqueue it after their transaction commits;
# a periodic schedule is not configured yet, so pending rows wait if this job is lost.
class AccountMailDeliveryDispatchJob < ApplicationJob
  queue_as :account_mail

  BATCH_SIZE = 50

  def perform
    AccountMailDelivery.transport_guard!
    AccountMailDelivery.uncached do
      mark_stalled_as_unknown
      dispatch_due
    end
  end

  private
    # An abandoned claim may already have been sent: it becomes unknown and is never retried automatically.
    # SKIP LOCKED leaves rows alone while a worker still holds them during emission.
    def mark_stalled_as_unknown
      cutoff = Time.current - AccountMailDelivery::SENDING_TIMEOUT
      AccountMailDelivery.where(status: "sending", attempted_at: ..cutoff).order(:id).limit(BATCH_SIZE).pluck(:id).each do |id|
        AccountMailDelivery.transaction do
          delivery = AccountMailDelivery.lock("FOR UPDATE SKIP LOCKED").find_by(id:, status: "sending", attempted_at: ..cutoff)
          delivery&.update!(status: "unknown", last_error_code: "sending_timeout")
        end
      end
    end

    def dispatch_due
      AccountMailDelivery.where(status: "pending", next_attempt_at: ..Time.current)
        .order(:next_attempt_at, :id).limit(BATCH_SIZE).pluck(:id).each do |id|
        scheduled = AccountMailDelivery.transaction do
          delivery = AccountMailDelivery.lock("FOR UPDATE SKIP LOCKED")
            .find_by(id:, status: "pending", next_attempt_at: ..Time.current)
          next false unless delivery

          AccountMailDelivery.recipient_guard!(delivery.recipient)
          # Redispatch stays possible if the job is lost; the worker claim makes duplicates harmless.
          delivery.update!(next_attempt_at: Time.current + AccountMailDelivery::REDISPATCH_DELAY)
          true
        end
        next unless scheduled

        job = AccountMailDeliveryJob.perform_later(id)
        raise AccountMailDelivery::EnqueueFailed, "Account mail delivery #{id} was not enqueued" unless job&.successfully_enqueued?
      end
    end
end
