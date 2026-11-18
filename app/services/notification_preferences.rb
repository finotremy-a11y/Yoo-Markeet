class NotificationPreferences
  class InvalidPreference < StandardError; end

  CONSENT_TEXT_VERSION = "notification-preferences-v1".freeze
  LEGACY_CONSENT_TEXT_VERSION = "legacy-promotional-email".freeze

  def self.enabled?(user:, category:, channel:)
    category, channel = validate_pair!(category, channel)
    user = User.find_by(id: user&.id)
    return false unless user&.active?
    return false if channel == "sms"
    if category == "promotions" && channel == "email"
      return false unless legacy_email_consent?(user)
    end

    preference = NotificationPreference.find_by(user:, category:, channel:)
    return preference.enabled? if preference
    return true if category == "promotions" && channel == "email"

    category == "direct_messages" && channel == "email"
  end

  def self.update!(actor:, category:, channel:, enabled:)
    category, channel = validate_pair!(category, channel)
    raise InvalidPreference unless [ true, false ].include?(enabled)
    raise Pundit::NotAuthorizedError unless actor&.id && Current.session&.user_id == actor.id

    User.transaction do
      user = User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
      session = Session.lock.find_by(id: Current.session.id, user_id: user&.id)
      now = Time.current
      valid_session = session && if user&.platform_admin?
        session.created_at > now - Session::ADMIN_MAX_AGE &&
          (session.last_activity_at || session.created_at) > now - Session::ADMIN_IDLE_TIMEOUT &&
          session.mfa_verified_at.present?
                                 else
        session.created_at > now - Session::ORDINARY_MAX_AGE
                                 end
      raise Pundit::NotAuthorizedError unless user&.active? && valid_session
      raise InvalidPreference if enabled && channel == "sms"
      raise InvalidPreference if enabled && category == "promotions" && channel == "email" && !user.email_verified?

      import_legacy_email!(user, session)
      preference = NotificationPreference.find_or_initialize_by(user:, category:, channel:)
      previous = preference.persisted? ? preference.enabled? : default_enabled?(category, channel)
      if category == "promotions" && channel == "email"
        previous &&= legacy_email_consent?(user)
      end
      unless preference.persisted? && preference.enabled? == enabled && previous == enabled
        preference.enabled = enabled
        preference.revision += 1
        preference.save!
        record_event!(preference, session, previous:, origin: "user", occurred_at: now,
          consent_text_version: CONSENT_TEXT_VERSION)
      end
      if category == "promotions" && channel == "email"
        consent_at = if enabled
          previous && user.promotional_emails_enabled? ? (user.promotional_consent_at || now) : now
        end
        user.update!(promotional_emails_enabled: enabled, promotional_consent_at: consent_at)
      end
      preference
    end
  end

  def self.validate_pair!(category, channel)
    category, channel = category.to_s, channel.to_s
    raise InvalidPreference unless NotificationPreference::CHANNELS_BY_CATEGORY.fetch(category, []).include?(channel)

    [ category, channel ]
  end
  private_class_method :validate_pair!

  def self.default_enabled?(category, channel)
    category == "direct_messages" && channel == "email"
  end
  private_class_method :default_enabled?

  def self.import_legacy_email!(user, session)
    return unless legacy_email_consent?(user)
    return if NotificationPreference.exists?(user:, category: "promotions", channel: "email")

    preference = NotificationPreference.create!(user:, category: "promotions", channel: "email", enabled: true, revision: 1)
    record_event!(preference, session, previous: nil, origin: "legacy_email",
      occurred_at: user.promotional_consent_at, consent_text_version: LEGACY_CONSENT_TEXT_VERSION)
  end
  private_class_method :import_legacy_email!

  def self.legacy_email_consent?(user)
    user.active? && user.email_verified? && user.promotional_emails_enabled? && user.promotional_consent_at.present?
  end
  private_class_method :legacy_email_consent?

  def self.record_event!(preference, session, previous:, origin:, occurred_at:, consent_text_version:)
    NotificationPreferenceEvent.create!(user: preference.user, actor: preference.user,
      notification_preference: preference, session_id: session.id, previous_enabled: previous,
      enabled: preference.enabled, revision: preference.revision, origin:, occurred_at:, consent_text_version:)
  end
  private_class_method :record_event!
end
