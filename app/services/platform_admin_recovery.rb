# Récupération manuelle de l'accès administrateur, réservée à une opération contrôlée (console) après
# un contrôle d'identité indépendant. Aucun lien e-mail ni adresse secondaire ne peut la déclencher.
# Le compte perd son rôle et tous ses facteurs : il doit se ré-enrôler (passkey + codes) puis être
# promu à nouveau par PlatformAdminPromotion.
class PlatformAdminRecovery
  def self.call(user:, verified_by:)
    raise ArgumentError, "The independent identity checker must be named" if verified_by.to_s.strip.blank?
    raise ArgumentError, "Only the platform administrator account can be recovered this way" unless user.platform_admin?

    alert_addresses = user.alert_email_addresses
    user.with_lock do
      user.update!(platform_admin: false, webauthn_user_handle: nil)
      user.sessions.destroy_all
      user.webauthn_credentials.destroy_all
      user.mfa_recovery_codes.destroy_all
      SecurityEvent.create!(
        event_type: "platform_admin_manual_recovery",
        subject_user_id: user.id,
        recorded_by: verified_by.to_s.strip,
        occurred_at: Time.current
      )
    end

    alert_addresses.each { |address| AccountMailer.with(recipient: address).platform_admin_recovery_alert.deliver_later }
    true
  end
end
