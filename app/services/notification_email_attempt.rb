class NotificationEmailAttempt
  LIMIT = 5
  STALE_AFTER = 15.minutes

  def self.claim(record, status: :status, attempts: :attempts, started: :updated_at, error_code: :last_error_code)
    record.with_lock do
      next unless record[status] == "pending" && record[attempts] < LIMIT
      next if block_given? && !yield(record)

      number = record[attempts] + 1
      record.update!(status => "sending", attempts => number, started => Time.current, error_code => nil)
      number
    end
  end

  def self.current?(record, number, status: :status, attempts: :attempts)
    record && record[status] == "sending" && record[attempts] == number
  end

  def self.recover(scope, status: :status, started: :updated_at, error_code: :last_error_code)
    scope.where(status => "sending", started => ..STALE_AFTER.ago)
      .update_all(status => "unknown", error_code => "InterruptedDelivery")
  end

  def self.deliver(record, status: :status, error_code: :last_error_code, sent: {}, scheduled: false)
    begin
      yield
    rescue Net::OpenTimeout => error
      attempts = status == :email_status ? record.email_attempts : record.attempts
      changes = { error_code => error.class.name, status => attempts < LIMIT ? "pending" : "failed" }
      changes[:next_email_attempt_at] = 1.minute.from_now if scheduled
      return record.update!(changes)
    rescue StandardError => error
      Rails.logger.error("Email delivery uncertain source=#{record.class.name} id=#{record.id}")
      return record.update!(status => "unknown", error_code => error.class.name.to_s.first(120))
    end

    record.update!(sent.merge(status => "sent", error_code => nil))
  end

  def self.claim_scheduled(record)
    claim(record, status: :email_status, attempts: :email_attempts, started: :email_attempted_at, error_code: :last_email_error) do |locked|
      locked.email_delivered_at.nil? && locked.email_suppressed_at.nil? &&
        (locked.next_email_attempt_at.nil? || locked.next_email_attempt_at <= Time.current)
    end
  end

  def self.recover_scheduled(scope)
    recover(scope, status: :email_status, started: :email_attempted_at, error_code: :last_email_error)
  end

  def self.deliver_scheduled(record, &block)
    deliver(record, status: :email_status, error_code: :last_email_error, scheduled: true,
      sent: { email_delivered_at: Time.current, next_email_attempt_at: nil }, &block)
  end
end
