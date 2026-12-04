class PrivateExportCleanupState < ApplicationRecord
  DOMAINS = %w[orders professional_customers].freeze
  ALERT_AFTER = 15.minutes

  validates :domain, inclusion: { in: DOMAINS }, uniqueness: true
  validates :monitoring_started_at, presence: true

  def alerts(at: Time.current)
    codes = []
    codes << "no_success" if (last_success_at || monitoring_started_at) <= at - ALERT_AFTER
    codes << "overdue" if oldest_due_at && oldest_due_at <= at - ALERT_AFTER
    codes << "partial_failure" if failed_count.positive?
    codes
  end
end
