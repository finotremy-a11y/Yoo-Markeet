# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  /\A(?:To|From|AccountSid|MessagingServiceSid|MessageSid|SmsSid|VerificationSid|X-Twilio-Signature|Signature|bodySHA256)\z/i,
  :consent, :declaration, :evidence, :recipient_digest, :representative_name, :representative_role, :confirmation_channel, :event_data,
  :billing_invoice_preview, :billing_invoice_review,
  :summary, :operation, :fulfillment, :group_name, :body, :title, :subject, :phone, :uploads, :shop_sender_first_name,
  :location, :instructions, :snapshot, :professional_customer, :professional_contact, :professional_address, :professional_customer_access,
  :passw, :email, :secret, :token, :correlation, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc, :recovery_code, :publicKeyCredential, :credential_id, :webauthn_user_handle, :siret, :vat_number, :contact_name, :contact_phone, :address_line_1, :address_line_2, :business_name, :postal_code, :city, :latitude, :longitude, :activity_description, :products_description, :access_reason, :reason, :file
]
Rails.application.config.filter_redirect += [
  /group-invitations/, /staff-invitations/, %r{/passwords/}, %r{/email_verifications/},
  %r{/email_changes/}, %r{/secondary_emails/}
]
