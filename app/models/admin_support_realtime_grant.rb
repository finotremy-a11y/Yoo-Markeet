class AdminSupportRealtimeGrant < ApplicationRecord
  belongs_to :session
  belongs_to :conversation

  def self.enabled?
    Rails.configuration.x.admin_support_realtime_enabled == true
  end

  def self.delete_expired!
    unless Rails.env.test? && enabled? && ENV["ADMIN_SUPPORT_GRANT_CLEANUP_ISOLATED_TEST"] == "1"
      raise SecurityError, "admin_support_realtime_grant cleanup is restricted to isolated tests"
    end

    # PostgreSQL rechecks this predicate after a concurrent row update.
    where("expires_at <= ?", Time.current).delete_all
  end
end
