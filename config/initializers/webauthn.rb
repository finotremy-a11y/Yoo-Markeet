origin = if Rails.env.production?
  ENV.fetch("WEBAUTHN_ORIGIN")
else
  ENV.fetch("WEBAUTHN_ORIGIN", "http://localhost:3000")
end

relying_party_id = if Rails.env.production?
  ENV.fetch("WEBAUTHN_RP_ID")
else
  ENV.fetch("WEBAUTHN_RP_ID", URI.parse(origin).host)
end

WebAuthn.configure do |config|
  config.allowed_origins = [ origin ]
  config.rp_id = relying_party_id
  config.rp_name = "YooMarkeet"
end
