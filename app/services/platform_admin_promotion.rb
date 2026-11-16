class PlatformAdminPromotion
  def self.call(user:)
    unless user.active? && user.email_verified? && user.platform_admin_mfa_configured? && user.platform_admin_recovery_configured?
      raise ArgumentError, "A verified, active account with a passkey and recovery codes is required"
    end

    user.with_lock do
      user.update!(platform_admin: true)
      user.sessions.destroy_all
    end
  end
end
