class AccountClosure
  def self.call(user:, password:)
    result = :not_allowed
    former_address = nil

    user.with_lock do
      next unless user.active? && !user.platform_admin? && !user.seller?
      unless user.authenticate(password)
        result = :invalid_password
        next
      end

      ongoing_orders = ActsAsTenant.without_tenant do
        Order.ongoing.where(user_id: user.id).exists?
      end
      if ongoing_orders
        result = :orders_pending
        next
      end

      active_group_role = ActsAsTenant.without_tenant do
        GroupMembership.exists?(user_id: user.id, role: %w[primary deputy], status: %w[active suspended])
      end
      if active_group_role
        result = :group_role_pending
        next
      end

      application = SellerApplication.lock.find_by(user_id: user.id)
      if application && (application.under_review? || (application.accepted? && application.shop&.closed_at.nil?))
        result = :seller_application_pending
        next
      end

      ShopStaffWorkflow.revoke_for_closed_account!(user)
      former_address = user.email_address
      temporary_password = SecureRandom.base64(48)
      user.update!(
        email_address: "closed-#{SecureRandom.hex(20)}@accounts.invalid",
        password: temporary_password,
        password_confirmation: temporary_password,
        account_closed_at: Time.current,
        email_verified_at: nil,
        unverified_account_expires_at: nil,
        email_verification_token_digest: nil,
        email_verification_token_expires_at: nil,
        pending_email_address: nil,
        email_change_token_digest: nil,
        email_change_token_expires_at: nil,
        secondary_email_address: nil,
        secondary_email_verified_at: nil,
        pending_secondary_email_address: nil,
        secondary_email_token_digest: nil,
        secondary_email_token_expires_at: nil,
        service_email_notifications: false,
        promotional_emails_enabled: false,
        promotional_consent_at: nil
      )
      user.sessions.destroy_all
      user.webauthn_credentials.destroy_all
      user.mfa_recovery_codes.destroy_all
      user.account_email_deliveries.delete_all
      PrivateDiscoveryCleanup.call(user: user)
      result = :closed
    end

    AccountMailer.with(recipient: former_address).closure_confirmation.deliver_later if result == :closed
    result
  end
end
