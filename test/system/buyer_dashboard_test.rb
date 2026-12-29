require "application_system_test_case"

class BuyerDashboardTest < ApplicationSystemTestCase
  test "buyer navigates to existing shortcuts on mobile and desktop" do
    user = users(:one)
    conversation = Conversation.create!(scope_kind: "direct", created_by: users(:two), subject: "Échange synthétique")
    conversation.conversation_participants.create!(user:, joined_at: Time.current)
    conversation.messages.create!(author: users(:two), body: "Message synthétique",
      idempotency_key: SecureRandom.uuid, status: "published", published_at: Time.current)
    seller = users(:two)
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme synthétique")
    order = ActsAsTenant.with_tenant(shop) do
      point = FulfillmentPoint.create!(name: "Point", mode: "pickup", location: "Lieu fictif")
      slot = point.fulfillment_slots.create!(shop:, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      Order.create!(user:, fulfillment_slot: slot, status: "submitted", submission_key: SecureRandom.uuid,
        summary_digest: "synthetic", summary: { "test" => "synthetic" },
        fulfillment_confirmation_required: false, subtotal_cents: 200, fee_cents: 0, total_cents: 200)
    end
    visit new_session_path
    fill_in "Adresse e-mail", with: user.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    click_link I18n.t("buyer_dashboard.title")

    [ 320, 375, 1280 ].each do |width|
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
        width:, height: 900, deviceScaleFactor: 1, mobile: false)
      assert_current_path buyer_dashboard_path
      assert_selector "h1", text: I18n.t("buyer_dashboard.title")
      assert_selector "aside p svg[aria-hidden=true]"
      assert_selector "section[aria-labelledby='buyer-cart-lines']", text: I18n.t("buyer_dashboard.cart_lines").upcase
      assert_selector "section[aria-labelledby='buyer-joined-groups']", text: I18n.t("buyer_dashboard.joined_groups").upcase
      assert_selector "section[aria-labelledby='buyer-conversations']", text: I18n.t("messaging.sender", number: users(:two).id)
      assert_selector "section[aria-labelledby='buyer-orders'] table tbody tr", text: I18n.t("orders.number", number: order.id)
      assert_no_text user.email_address
      assert_equal width, page.evaluate_script("window.innerWidth")
      within "aside nav" do
        assert_selector "a[aria-current='page'][href='#{buyer_dashboard_path}']", text: I18n.t("buyer_dashboard.dashboard")
        assert_link I18n.t("buyer_dashboard.conversations"), href: conversations_path
      end
      if width < 640
        assert page.evaluate_script("document.querySelector('header nav').getBoundingClientRect().height <= 56"),
          "Mobile navigation is too tall at #{width}px"
        nav_target = find("header nav a[href='#{groups_path}']", visible: :all).native
        60.times do
          page.driver.browser.action.send_keys(:tab).perform
          break if page.driver.browser.switch_to.active_element == nav_target
        end
        assert_equal nav_target, page.driver.browser.switch_to.active_element, "Keyboard cannot reach mobile navigation at #{width}px"
        visible = Selenium::WebDriver::Wait.new(timeout: 3).until do
          page.evaluate_script(<<~JS, nav_target)
            (() => {
              const nav = document.querySelector("header nav").getBoundingClientRect();
              const link = arguments[0].getBoundingClientRect();
              return link.left >= nav.left - 1 && link.right <= nav.right + 1;
            })()
          JS
        end
        assert visible, "Focused navigation link is clipped at #{width}px"
      end
      sidebar_target = find("aside nav a[href='#{account_path}']", visible: :all).native
      80.times do
        page.driver.browser.action.send_keys(:tab).perform
        break if page.driver.browser.switch_to.active_element == sidebar_target
      end
      assert_equal sidebar_target, page.driver.browser.switch_to.active_element, "Keyboard cannot reach the sidebar at #{width}px"
      if width < 1024
        visible = Selenium::WebDriver::Wait.new(timeout: 3).until do
          page.evaluate_script(<<~JS, sidebar_target)
            (() => {
              const nav = document.querySelector("aside nav").getBoundingClientRect();
              const link = arguments[0].getBoundingClientRect();
              return link.left >= nav.left - 1 && link.right <= nav.right + 1;
            })()
          JS
        end
        assert visible, "Focused sidebar link is clipped at #{width}px"
      end
      page.driver.browser.action.send_keys(:enter).perform
      assert_current_path account_path
      visit buyer_dashboard_path
      region = find("section[aria-labelledby='buyer-orders'] [role=region][tabindex='0']").native
      80.times do
        page.driver.browser.action.send_keys(:tab).perform
        break if page.driver.browser.switch_to.active_element == region
      end
      assert_equal region, page.driver.browser.switch_to.active_element, "Keyboard cannot reach the order table at #{width}px"
      if width < 640
        assert page.evaluate_script("arguments[0].scrollWidth > arguments[0].clientWidth", region)
        10.times { page.driver.browser.action.send_keys(:arrow_right).perform }
        assert Selenium::WebDriver::Wait.new(timeout: 3).until { page.evaluate_script("arguments[0].scrollLeft > 0", region) },
          "Order table cannot be scrolled at #{width}px"
      end
      visit buyer_dashboard_path
      within "main" do
        assert_link I18n.t("buyer_dashboard.orders"), href: orders_path
        assert_link I18n.t("buyer_dashboard.carts"), href: carts_path
        assert_link I18n.t("buyer_dashboard.favorites"), href: catalog_favorites_path
        assert_link I18n.t("buyer_dashboard.groups"), href: groups_path
        assert_link I18n.t("buyer_dashboard.conversations"), href: conversations_path
        assert_link I18n.t("buyer_dashboard.notifications"), href: personal_notifications_path
        assert_link I18n.t("buyer_dashboard.account"), href: account_path
        assert_no_selector "form"
      end
      conversation_target = find("section[aria-labelledby='buyer-conversations'] a[href='#{conversation_path(conversation)}']").native
      80.times do
        page.driver.browser.action.send_keys(:tab).perform
        break if page.driver.browser.switch_to.active_element == conversation_target
      end
      assert_equal conversation_target, page.driver.browser.switch_to.active_element, "Keyboard cannot reach the conversation at #{width}px"
      page.driver.browser.action.send_keys(:enter).perform
      assert_current_path conversation_path(conversation)
      visit buyer_dashboard_path
      target = find("section[aria-labelledby='buyer-shortcuts'] a[href='#{catalog_favorites_path}']").native
      80.times do
        page.driver.browser.action.send_keys(:tab).perform
        break if page.driver.browser.switch_to.active_element == target
      end
      assert_equal target, page.driver.browser.switch_to.active_element, "Keyboard cannot reach favorites at #{width}px"
      page.driver.browser.action.send_keys(:enter).perform
      assert_current_path catalog_favorites_path
      visit buyer_dashboard_path
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
    end
  ensure
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
    ActsAsTenant.current_tenant = nil
  end
end
