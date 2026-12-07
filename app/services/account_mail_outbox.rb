class AccountMailOutbox
  def self.enabled?
    Rails.env.test? && Rails.configuration.x.account_mail_outbox_enabled == true
  end

  def self.register(user:, token:)
    created = false
    User.transaction do
      if user.save
        raise "Unable to reserve verification request" unless AccountEmailDelivery.reserve!(user:, purpose: "email_verification")

        add!(user:, kind: "email_verification", recipient_role: "primary", recipient: user.email_address,
          token:, expires_at: user.email_verification_token_expires_at)
        created = true
      end
    end
    schedule! if created
    created
  end

  def self.verification(user:)
    created = false
    user.with_lock do
      if user.account_closed_at.nil? && !user.email_verified? && user.unverified_account_expires_at&.future? &&
          AccountEmailDelivery.reserve!(user:, purpose: "email_verification")
        token = SecureRandom.urlsafe_base64(32)
        deadline = 24.hours.from_now
        user.update!(email_verification_token_digest: Digest::SHA256.hexdigest(token),
          email_verification_token_expires_at: deadline)
        add!(user:, kind: "email_verification", recipient_role: "primary", recipient: user.email_address,
          token:, expires_at: deadline)
        created = true
      end
    end
    schedule! if created
  end

  def self.password_reset(user:, address:)
    created = false
    user.with_lock do
      if user.active? && user.email_verified? && !user.platform_admin? && user.email_address == address &&
          AccountEmailDelivery.reserve!(user:, purpose: "password_reset")
        requested_at = Time.current
        token = user.generate_token_for(:account_mail_password_reset)
        add!(user:, kind: "password_reset", recipient_role: "primary", recipient: user.email_address,
          token:, expires_at: requested_at + 24.hours)
        created = true
      end
    end
    schedule! if created
  end

  def self.primary_change(user:, address:, password:)
    result = :unavailable
    user.with_lock do
      if !user.active?
        result = :unavailable
      elsif !user.email_verified?
        result = :verification_required
      elsif !user.authenticate(password)
        result = :invalid_password
      elsif address.blank? || address == user.email_address || User.exists?(email_address: address)
        result = :unavailable
      elsif !AccountEmailDelivery.reserve!(user:, purpose: "email_change")
        result = :rate_limited
      else
        token = SecureRandom.urlsafe_base64(32)
        deadline = 24.hours.from_now
        old_address = user.email_address
        user.update!(pending_email_address: address, email_change_token_digest: Digest::SHA256.hexdigest(token),
          email_change_token_expires_at: deadline)
        key = SecureRandom.uuid
        add!(user:, request_key: key, kind: "email_change_confirmation", recipient_role: "pending_primary",
          recipient: address, token:, expires_at: deadline)
        add!(user:, request_key: key, kind: "email_change_alert", recipient_role: "primary",
          recipient: old_address, details: address)
        result = :created
      end
    end
    schedule! if result == :created
    result
  end

  def self.secondary_change(user:, address:, password:)
    result = :unavailable
    user.with_lock do
      if !user.active?
        result = :unavailable
      elsif !user.email_verified?
        result = :verification_required
      elsif !user.authenticate(password)
        result = :invalid_password
      elsif address.blank?
        result = :blank
      elsif address == user.email_address || address == user.secondary_email_address
        result = :unchanged
      elsif !AccountEmailDelivery.reserve!(user:, purpose: "secondary_email")
        result = :rate_limited
      else
        token = SecureRandom.urlsafe_base64(32)
        deadline = 24.hours.from_now
        old_address = user.secondary_email_address if user.secondary_email_verified_at.present?
        user.update!(pending_secondary_email_address: address, secondary_email_token_digest: Digest::SHA256.hexdigest(token),
          secondary_email_token_expires_at: deadline)
        key = SecureRandom.uuid
        add!(user:, request_key: key, kind: "secondary_email_confirmation", recipient_role: "pending_secondary",
          recipient: address, token:, expires_at: deadline)
        if old_address
          add!(user:, request_key: key, kind: "secondary_email_alert", recipient_role: "former_secondary",
            recipient: old_address, details: address)
        end
        result = :created
      end
    end
    schedule! if result == :created
    result
  end

  def self.add!(user:, kind:, recipient_role:, recipient:, request_key: SecureRandom.uuid, token: nil, details: nil, expires_at: nil)
    raise "Account mail outbox is restricted to tests" unless enabled?
    raise "Account mail outbox requires a transaction" unless User.connection.transaction_open?

    details = details.nil? ? {} : { new_address: details }
    AccountMailDelivery.create!(user:, request_key:, kind:, recipient_role:, recipient:, token:, details:, expires_at:)
  end

  def self.schedule!
    raise "Account mail outbox is restricted to tests" unless enabled?

    ActiveRecord.after_all_transactions_commit do
      begin
        job = AccountMailDeliveryDispatchJob.perform_later
        raise AccountMailDelivery::EnqueueFailed, "Relay enqueue was rejected" unless job&.successfully_enqueued?
      rescue StandardError => error
        report = AccountMailDelivery::EnqueueFailed.new("Account mail relay enqueue failed (#{error.class.name})")
        Rails.logger.error(report.message)
        Rails.error.report(report, handled: true, context: { operation: "account_mail_relay_enqueue" })
      end
    end
  end
end
