class PhoneContacts
  class EncryptionUnavailable < StandardError; end

  def self.encryption_ready?
    ActiveRecord::Encryption.config.has_primary_key? &&
      ActiveRecord::Encryption.config.has_key_derivation_salt?
  end

  def self.update!(actor:, phone_number:)
    raise EncryptionUnavailable unless encryption_ready?

    UserPhoneContact.transaction do
      ConversationWorkflow.lock_actor!(actor)
      raise Pundit::NotAuthorizedError unless actor.email_verified?

      contact = UserPhoneContact.lock.find_or_initialize_by(user: actor)
      contact.phone_number = phone_number.to_s.strip
      if contact.persisted? && contact.phone_number_changed?
        contact.revision += 1
        contact.verified_at = nil
        contact.sms_consent_at = nil
        contact.sms_consent_revision = nil
      end
      contact.save!
      contact
    end
  end
end
