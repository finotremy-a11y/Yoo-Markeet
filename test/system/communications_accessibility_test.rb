require "application_system_test_case"
require_relative "../support/group_order_test_setup"

class CommunicationsAccessibilitySystemTest < ApplicationSystemTestCase
  include GroupOrderTestSetup

  setup do
    build_group_order_scenario
    Current.reset
    ActsAsTenant.current_tenant = nil
    page.driver.browser.manage.window.resize_to(375, 955)
  end

  teardown do
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "provisional communication pages expose named controls and readable text to the browser accessibility tree" do
    sign_in(@seller)
    [
      new_conversation_path,
      notification_preferences_path,
      personal_notifications_path,
      new_communication_path
    ].each do |path|
      assert_page_accessibility_at_zoom(path)
    end

    click_button I18n.t("navigation.sign_out")
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Clé de test")
    recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
    PlatformAdminPromotion.call(user: admin)
    sign_in_admin(admin, recovery_code)
    [ admin_communication_deliveries_path(family: "service"), admin_communication_moderation_events_path ].each do |path|
      assert_page_accessibility_at_zoom(path)
    end
  end

  test "server validation errors receive keyboard focus" do
    visit new_session_path
    fill_in "Adresse e-mail", with: "unknown@example.test"
    fill_in "Mot de passe", with: "wrong-password"
    click_button "Se connecter"
    assert_selector "#alert[role=alert][tabindex='-1'][autofocus]"
    assert_equal "alert", page.driver.browser.switch_to.active_element.attribute("id")
  end

  private
    def assert_page_accessibility_at_zoom(path)
      [ 375, 1280 ].each do |viewport_width|
        page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
          width: viewport_width, height: 955, deviceScaleFactor: 1, mobile: false)
        visit path
        assert_accessible_page(path)
        page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
          width: (viewport_width / 2.0).ceil, height: 955, deviceScaleFactor: 1, mobile: false)
        overflow = page.evaluate_script(<<~JS)
          (() => {
            const width = document.documentElement.clientWidth;
            return Array.from(document.querySelectorAll("body *"))
              .filter(element => element.getBoundingClientRect().right > width + 1)
              .map(element => ({ tag: element.tagName, className: String(element.className), right: element.getBoundingClientRect().right, width }));
          })()
        JS
        assert_empty overflow, "Horizontal overflow at 200% zoom-equivalent viewport on #{path} (#{viewport_width}px)"
      end
    end

    def sign_in(user)
      visit new_session_path
      fill_in "Adresse e-mail", with: user.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_button I18n.t("navigation.sign_out")
    end

    def sign_in_admin(admin, recovery_code)
      visit new_session_path
      fill_in "Adresse e-mail", with: admin.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_current_path new_platform_mfa_session_path
      fill_in "recovery_code", with: recovery_code
      page.find("#recovery_code").send_keys(:enter)
      assert_current_path root_path, wait: 10
      assert_button I18n.t("navigation.sign_out")
    end

    def assert_accessible_page(path)
      tree = page.driver.browser.execute_cdp("Accessibility.getFullAXTree")
      nodes = tree.fetch("nodes").reject { |node| node["ignored"] }
      controls = nodes.select { |node| %w[button link textbox combobox checkbox radio switch].include?(node.dig("role", "value")) }
      unnamed = controls.filter_map do |node|
        node.dig("role", "value") unless node.dig("name", "value").to_s.strip.present?
      end
      assert_empty unnamed, "Unnamed controls on #{path}"
      assert nodes.any? { |node| node.dig("role", "value") == "main" }, "No main landmark on #{path}"
      assert nodes.any? { |node| node.dig("role", "value") == "heading" }, "No heading in accessibility tree on #{path}"
      assert page.has_css?("main h1"), "No level-one heading on #{path}"
      assert_empty page.evaluate_script(contrast_failures_script), "Contrast failures on #{path}"
    end

    def contrast_failures_script
      <<~JS
        (() => {
          const rgb = value => {
            const parts = value.match(/[\\d.]+/g);
            return parts ? [Number(parts[0]), Number(parts[1]), Number(parts[2]), parts[3] === undefined ? 1 : Number(parts[3])] : null;
          };
          const luminance = color => {
            const channels = color.slice(0, 3).map(value => value / 255).map(value =>
              value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4
            );
            return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2];
          };
          const failures = [];
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          while (walker.nextNode()) {
            const node = walker.currentNode;
            if (!node.textContent.trim()) continue;
            const element = node.parentElement;
            if (!element || element.closest('[aria-hidden="true"]')) continue;
            const style = getComputedStyle(element);
            if (style.display === 'none' || style.visibility === 'hidden' || Number(style.opacity) === 0) continue;
            const rect = element.getBoundingClientRect();
            if (!rect.width || !rect.height) continue;
            const foreground = rgb(style.color);
            if (!foreground || foreground[3] < 0.99) continue;
            let background = [255, 255, 255];
            for (let ancestor = element; ancestor; ancestor = ancestor.parentElement) {
              const layer = rgb(getComputedStyle(ancestor).backgroundColor);
              if (!layer || layer[3] === 0) continue;
              background = layer.slice(0, 3).map((value, index) => value * layer[3] + background[index] * (1 - layer[3]));
              if (layer[3] === 1) break;
            }
            const pair = [luminance(foreground), luminance(background)].sort((a, b) => b - a);
            const ratio = (pair[0] + 0.05) / (pair[1] + 0.05);
            const size = parseFloat(style.fontSize);
            const large = size >= 24 || (size >= 18.66 && Number(style.fontWeight) >= 700);
            if (ratio < (large ? 3 : 4.5)) failures.push({ text: node.textContent.trim().slice(0, 40), ratio: Math.round(ratio * 100) / 100 });
          }
          return failures;
        })()
      JS
    end
end
