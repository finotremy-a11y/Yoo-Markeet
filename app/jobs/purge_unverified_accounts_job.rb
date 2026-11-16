class PurgeUnverifiedAccountsJob < ApplicationJob
  queue_as :default

  def perform(at: Time.current)
    User.where(email_verified_at: nil)
      .where(unverified_account_expires_at: ..at)
      .find_each do |user|
        user.with_lock do
          if user.email_verified_at.nil? && user.unverified_account_expires_at && user.unverified_account_expires_at <= at
            PrivateDiscoveryCleanup.call(user: user)
            user.destroy!
          end
        end
      end
  end
end
