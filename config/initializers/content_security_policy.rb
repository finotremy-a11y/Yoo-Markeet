# Be sure to restart your server when you modify this file.

Rails.application.config.content_security_policy do |policy|
  policy.default_src :self
  policy.base_uri :self
  policy.connect_src :self, :wss
  policy.font_src :self, :data
  policy.form_action :self
  policy.frame_ancestors :none
  policy.img_src :self, :data
  policy.manifest_src :self
  policy.object_src :none
  policy.script_src :self
  policy.style_src :self
end

Rails.application.config.content_security_policy_nonce_generator = ->(_request) { SecureRandom.base64(16) }
Rails.application.config.content_security_policy_nonce_directives = %w[script-src]
Rails.application.config.content_security_policy_nonce_auto = true
