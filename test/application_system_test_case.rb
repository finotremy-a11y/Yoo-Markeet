require "test_helper"

# Le RP ID WebAuthn doit être un nom de domaine : toutes les sessions système utilisent localhost
# avec un port fixe pour que le serveur Capybara et l'origine WebAuthn restent cohérents.
SYSTEM_TEST_PORT = Integer(ENV.fetch("SYSTEM_TEST_PORT", 39_071))
SYSTEM_TEST_ORIGIN = "http://localhost:#{SYSTEM_TEST_PORT}".freeze
Capybara.server_host = "127.0.0.1"
Capybara.server_port = SYSTEM_TEST_PORT
Capybara.app_host = SYSTEM_TEST_ORIGIN
WebAuthn.configuration.allowed_origins = [ SYSTEM_TEST_ORIGIN ]
WebAuthn.configuration.rp_id = "localhost"

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  driven_by :selenium, using: :headless_chrome, screen_size: [ 1400, 1400 ] do |options|
    # Chrome's password-manager UI intercepts native clicks after fixture logins.
    options.add_preference("credentials_enable_service", false)
    options.add_preference("profile.password_manager_enabled", false)
    options.add_preference("profile.password_manager_leak_detection", false)
    options.binary = ENV["CHROME_BIN"] if ENV["CHROME_BIN"]
    options.add_argument("--no-sandbox") if ENV["CHROME_NO_SANDBOX"]
  end
end
