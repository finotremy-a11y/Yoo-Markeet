require "application_system_test_case"

class ConversationsSystemTest < ApplicationSystemTestCase
  setup do
    @author = User.create!(email_address: "mobile-messages@example.com", password: "password", email_verified_at: Time.current)
    @recipient = User.create!(email_address: "mobile-recipient@example.com", password: "password", email_verified_at: Time.current)
    page.driver.browser.manage.window.resize_to(375, 812)
  end

  teardown do
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
  end

  test "mobile direct exchange is readable by its recipient and has no horizontal overflow" do
    visit new_session_path
    fill_in "Adresse e-mail", with: @author.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    click_link I18n.t("messaging.title"), exact: true
    click_link I18n.t("messaging.new")
    fill_in I18n.t("messaging.subject"), with: "Question personnelle"
    fill_in I18n.t("messaging.recipient"), with: @recipient.email_address
    click_button I18n.t("messaging.start")
    assert_text "Question personnelle"
    fill_in I18n.t("messaging.body"), with: "Bonjour, une question sur les produits."
    click_button I18n.t("messaging.send"), exact: true
    assert_text "Bonjour, une question sur les produits."
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    click_button I18n.t("navigation.sign_out")
    visit new_session_path
    fill_in "Adresse e-mail", with: @recipient.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    click_link I18n.t("messaging.title"), exact: true
    click_link "Question personnelle"
    assert_text "Bonjour, une question sur les produits."
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
  end

  test "shop refresh preserves an older page, draft and prepared file until recent messages are requested" do
    shop_conversation = create_shop_conversation
    23.times do |index|
      shop_conversation.messages.create!(author: @author, body: "Ancien #{index} " + ("ligne " * 120),
        idempotency_key: "old-#{index}", status: "published", published_at: Time.current)
    end
    login_as(@recipient)
    visit conversation_path(shop_conversation, page: 2)
    assert_selector "[data-controller~='conversation-refresh']"
    fill_in I18n.t("messaging.body"), with: "Brouillon à conserver"
    attach_file I18n.t("messaging.files"), Rails.root.join("test/fixtures/users.yml")
    page.execute_script("window.scrollTo(0, document.body.scrollHeight)")
    assert_operator page.evaluate_script("window.scrollY"), :>, 0
    original_position = page.evaluate_script("document.querySelector('article').getBoundingClientRect().top")

    message = shop_conversation.messages.create!(author: @author, body: "Nouveau message visible",
      idempotency_key: "new", status: "published", published_at: Time.current)
    MessageNotification.record!(message)
    notification = PersonalNotification.find_by!(user: @recipient,
      message_notification: MessageNotification.find_by!(message:, recipient: @recipient))
    refresh_conversation
    assert_text I18n.t("messaging.refresh.new")
    assert_no_text "Nouveau message visible"
    assert_in_delta original_position, page.evaluate_script("document.querySelector('article').getBoundingClientRect().top"), 1
    assert_equal "Brouillon à conserver", find_field(I18n.t("messaging.body")).value
    assert_equal "users.yml", page.evaluate_script("document.querySelector('input[type=file]').files[0].name")
    assert_nil notification.reload.read_at

    first("textarea[name='message_report[reason]']").fill_in with: "Signalement en cours"
    page.execute_script("document.querySelector('[data-conversation-refresh-target=update]').click()")
    assert_text I18n.t("messaging.refresh.report_draft")
    assert_equal "Signalement en cours", first("textarea[name='message_report[reason]']").value
    first("textarea[name='message_report[reason]']").fill_in with: ""
    page.execute_script("document.querySelector('[data-conversation-refresh-target=update]').click()")
    assert_text "Nouveau message visible"
    assert_equal "1", URI.parse(page.current_url).query.split("=").last
    assert_equal "Brouillon à conserver", find_field(I18n.t("messaging.body")).value
    assert_equal "users.yml", page.evaluate_script("document.querySelector('input[type=file]').files[0].name")
    assert_nil notification.reload.read_at
  end

  test "shop refresh distinguishes network failure from a confirmed permission withdrawal" do
    shop_conversation = create_shop_conversation
    login_as(@staff)
    visit conversation_path(shop_conversation)
    fill_in I18n.t("messaging.body"), with: "Brouillon conservé"
    page.execute_script(<<~JS)
      window.originalConversationFetch = window.fetch
      window.fetch = () => Promise.reject(new Error("offline"))
    JS
    refresh_conversation
    assert_text I18n.t("messaging.refresh.error")
    assert_text "Conversation boutique"
    assert_equal "Brouillon conservé", find_field(I18n.t("messaging.body")).value

    page.execute_script("window.fetch = window.originalConversationFetch")
    refresh_conversation
    assert_no_text I18n.t("messaging.refresh.error")
    assert_equal "Brouillon conservé", find_field(I18n.t("messaging.body")).value
    ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission: "messaging").destroy! }
    refresh_conversation
    assert_text I18n.t("messaging.refresh.denied")
    assert_no_text "Conversation boutique"
    assert_no_field I18n.t("messaging.body")
    assert_no_button I18n.t("messaging.send")
  end

  test "shop refresh receives a signal, retains unread status and stops when hidden or disconnected" do
    shop_conversation = create_shop_conversation
    shop_conversation.messages.create!(author: @author, body: "Premier message",
      idempotency_key: "first", status: "published", published_at: Time.current)
    login_as(@recipient)
    visit conversation_path(shop_conversation)
    assert_text "Premier message"
    wait_for_cable
    fill_in I18n.t("messaging.body"), with: "Brouillon"
    page.execute_script("document.querySelector('[data-conversation-refresh-target=list]').scrollIntoView()")
    message = shop_conversation.messages.create!(author: @author, body: "Message temps réel",
      idempotency_key: "timed", status: "published", published_at: Time.current)
    MessageNotification.record!(message)
    notification = PersonalNotification.find_by!(user: @recipient,
      message_notification: MessageNotification.find_by!(message:, recipient: @recipient))

    assert_text "Message temps réel", wait: 5
    assert_equal "Brouillon", find_field(I18n.t("messaging.body")).value
    assert_nil notification.reload.read_at

    lifecycle = page.evaluate_async_script(<<~JS)
      const done = arguments[arguments.length - 1]
      const element = document.querySelector("[data-controller~='conversation-refresh']")
      const controller = window.Stimulus.getControllerForElementAndIdentifier(element, "conversation-refresh")
      const originalFetch = window.fetch
      let requests = 0
      let aborted = 0
      let hidden = false
      Object.defineProperty(document, "hidden", { configurable: true, get: () => hidden })
      window.fetch = (_url, options) => {
        requests += 1
        return new Promise((_resolve, reject) => {
          options.signal.addEventListener("abort", () => {
            aborted += 1
            reject(new DOMException("Aborted", "AbortError"))
          })
        })
      }
      controller.refresh(false)
      controller.refresh(false)
      hidden = true
      document.dispatchEvent(new Event("visibilitychange"))
      controller.refresh(false)
      Promise.resolve().then(() => Promise.resolve()).then(() => {
        const hiddenRequests = requests
        hidden = false
        document.dispatchEvent(new Event("visibilitychange"))
        controller.refresh(false)
        element.remove()
        return Promise.resolve().then(() => Promise.resolve()).then(() => {
          window.fetch = originalFetch
          delete document.hidden
          done({ requests, aborted, hiddenRequests })
        })
      })
    JS
    assert_equal 1, lifecycle.fetch("hiddenRequests")
    assert_equal 2, lifecycle.fetch("requests")
    assert_equal 2, lifecycle.fetch("aborted")
  end

  test "reconnection and the sixty-second fallback reconcile missed signals" do
    shop_conversation = create_shop_conversation
    shop_conversation.messages.create!(author: @author, body: "Message initial",
      idempotency_key: "initial", status: "published", published_at: Time.current)
    login_as(@recipient)
    visit conversation_path(shop_conversation)
    wait_for_cable
    page.execute_script("document.querySelector('[data-conversation-refresh-target=list]').scrollIntoView()")
    page.execute_script(<<~JS)
      window.Stimulus.getControllerForElementAndIdentifier(
        document.querySelector("[data-controller~='conversation-refresh']"), "conversation-refresh"
      ).consumer.disconnect()
    JS
    Timeout.timeout(5) do
      sleep 0.05 while page.evaluate_script(<<~JS)
        (() => {
          const controller = window.Stimulus.getControllerForElementAndIdentifier(
            document.querySelector("[data-controller~='conversation-refresh']"), "conversation-refresh")
          return controller?.cableConnected === true && !controller.request
        })()
      JS
    end
    shop_conversation.messages.create!(author: @author, body: "Pendant la coupure",
      idempotency_key: "missed", status: "published", published_at: Time.current)
    page.execute_script(<<~JS)
      window.Stimulus.getControllerForElementAndIdentifier(
        document.querySelector("[data-controller~='conversation-refresh']"), "conversation-refresh"
      ).consumer.connect()
    JS
    wait_for_cable
    assert_text "Pendant la coupure", wait: 5

    Rails.configuration.x.shop_conversation_cable_enabled = false
    shop_conversation.messages.create!(author: @author, body: "Signal perdu",
      idempotency_key: "lost", status: "published", published_at: Time.current)
    Rails.configuration.x.shop_conversation_cable_enabled = true
    delay = page.evaluate_script(<<~JS)
      (() => {
        const controller = window.Stimulus.getControllerForElementAndIdentifier(
          document.querySelector("[data-controller~='conversation-refresh']"), "conversation-refresh")
        const original = window.setTimeout
        let delay
        window.setTimeout = (callback, milliseconds) => { delay = milliseconds; return original(callback, 0) }
        controller.schedule()
        window.setTimeout = original
        return delay
      })()
    JS
    assert_equal 60_000, delay
    assert_text "Signal perdu", wait: 5
  ensure
    Rails.configuration.x.shop_conversation_cable_enabled = true
  end

  test "a signal after staff revocation triggers an authorized HTTP refusal" do
    shop_conversation = create_shop_conversation
    login_as(@staff)
    visit conversation_path(shop_conversation)
    wait_for_cable
    ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission: "messaging").destroy! }
    shop_conversation.messages.create!(author: @recipient, body: "Secret après retrait",
      idempotency_key: "after-revocation", status: "published", published_at: Time.current)
    assert_text I18n.t("messaging.refresh.denied"), wait: 5
    assert_no_text "Conversation boutique"
    assert_no_text "Secret après retrait"
    assert_no_button I18n.t("messaging.send")
  end

  test "direct, group and support conversations receive only authorized messages without reading notifications" do
    owner = User.create!(email_address: "realtime-group-owner@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: owner, status: "accepted")
    shop = Shop.create!(user: owner, seller_application: application, name: "Boutique temps réel")
    ActsAsTenant.with_tenant(shop) do
      @realtime_group = Group.create!(name: "Groupe temps réel")
      @realtime_group.group_memberships.create!(user: @recipient, role: "primary", joined_at: 1.day.ago)
      @realtime_group.update!(status: "active")
    end

    admin = User.create!(email_address: "realtime-support-admin@example.com", password: "password",
      email_verified_at: Time.current)
    admin.update_columns(platform_admin: true)
    Current.session = @author.sessions.create!
    direct = ConversationWorkflow.create!(actor: @author, scope_kind: "direct", recipient: @recipient, subject: "Direct")
    Current.session = owner.sessions.create!
    group = ConversationWorkflow.create!(actor: owner, scope_kind: "group", group: @realtime_group, shop:, subject: "Groupe")
    support = Conversation.create!(created_by: @recipient, scope_kind: "support", subject: "Support")
    [ admin, @recipient ].each { |user| support.conversation_participants.create!(user:, joined_at: Time.current) }
    Current.session = @recipient.sessions.create!
    NotificationPreferences.update!(actor: @recipient, category: "group_announcements", channel: "app", enabled: true)
    Current.reset

    login_as(@recipient)
    [ [ direct, @author ], [ group, owner ], [ support, admin ] ].each do |conversation, author|
      visit conversation_path(conversation)
      wait_for_cable
      fill_in I18n.t("messaging.body"), with: "Brouillon"
      page.execute_script("document.querySelector('[data-conversation-refresh-target=list]').scrollIntoView()")
      message = conversation.messages.create!(author:, body: "Message #{conversation.scope_kind}",
        idempotency_key: "real-time", status: "published", published_at: Time.current)
      MessageNotification.record!(message)
      notification = PersonalNotification.find_by!(user: @recipient,
        message_notification: MessageNotification.find_by!(message:, recipient: @recipient))
      assert_text "Message #{conversation.scope_kind}", wait: 5
      assert_equal "Brouillon", find_field(I18n.t("messaging.body")).value
      assert_nil notification.reload.read_at
    end
  end

  test "administrator support falls back and recovers before hiding revoked access" do
    if ENV["ADMIN_SUPPORT_SOLID_CABLE_DATABASE_URL"].present?
      SolidCable.configure(adapter: "solid_cable", autotrim: false)
      SolidCable::Record.establish_connection(ENV.fetch("ADMIN_SUPPORT_SOLID_CABLE_DATABASE_URL"))
      ActionCable.server.config.cable = { "adapter" => "solid_cable" }
      ActionCable.server.restart
      assert_instance_of ActionCable::SubscriptionAdapter::SolidCable, ActionCable.server.pubsub
      assert_equal URI.parse(ENV.fetch("ADMIN_SUPPORT_SOLID_CABLE_DATABASE_URL")).path.delete_prefix("/"),
        SolidCable::Message.connection_db_config.database
    end
    admin = User.create!(email_address: "system-live-admin@example.com", password: "password", email_verified_at: Time.current)
    admin.update_columns(platform_admin: true)
    admin_session = admin.sessions.create!(mfa_verified_at: Time.current, last_activity_at: Time.current)
    conversation = Conversation.create!(scope_kind: "support", subject: "Support privé", created_by: @recipient)
    [ admin, @recipient ].each { |user| conversation.conversation_participants.create!(user:, joined_at: Time.current) }
    conversation.messages.create!(author: @recipient, body: "Premier message privé", idempotency_key: "first-support",
      published_at: Time.current)

    visit new_session_path
    jar = ActionDispatch::TestRequest.create.cookie_jar
    jar.signed[:session_id] = admin_session.id
    page.driver.browser.manage.add_cookie(name: "session_id", value: jar[:session_id], path: "/")
    visit conversations_path
    fill_in I18n.t("messaging.access_reason"), with: "Assistance synthétique"
    click_button I18n.t("messaging.authorize_access")
    click_link "Support privé"
    wait_for_cable
    fill_in I18n.t("messaging.body"), with: "Brouillon administrateur"

    page.execute_script(<<~JS)
      const controller = window.Stimulus.getControllerForElementAndIdentifier(
        document.querySelector("[data-controller~='conversation-refresh']"), "conversation-refresh")
      controller.disconnectCable()
      window.originalAdminFetch = window.fetch
      window.fetch = (url, options) => options.method === "POST" && url.includes("admin_support_realtime_grant") ?
        Promise.resolve(new Response("", {status: 503})) : window.originalAdminFetch(url, options)
      controller.prepareCable()
    JS
    assert_text I18n.t("messaging.refresh.realtime_error")
    assert_text "Premier message privé"
    assert_equal "Brouillon administrateur", find_field(I18n.t("messaging.body")).value
    conversation.messages.create!(author: @recipient, body: "Pendant la panne", idempotency_key: "missed-support",
      published_at: Time.current)
    refresh_conversation
    assert_text I18n.t("messaging.refresh.realtime_error")
    assert_text "Pendant la panne"

    page.execute_script(<<~JS)
      window.fetch = window.originalAdminFetch
      const controller = window.Stimulus.getControllerForElementAndIdentifier(
        document.querySelector("[data-controller~='conversation-refresh']"), "conversation-refresh")
      controller.grantRetryAt = 0
      controller.prepareCable()
    JS
    wait_for_cable
    assert_no_text I18n.t("messaging.refresh.realtime_error")
    conversation.messages.create!(author: @recipient, body: "Après reprise", idempotency_key: "recovered-support",
      published_at: Time.current)
    assert_text "Après reprise", wait: 5
    if ENV["ADMIN_SUPPORT_SOLID_CABLE_DATABASE_URL"].present?
      payloads = SolidCable::Message.pluck(:payload).join
      assert_includes payloads, "refresh"
      assert_not_includes payloads, "Assistance synthétique"
      assert_not_includes payloads, "Après reprise"
    end
    assert_equal "Brouillon administrateur", find_field(I18n.t("messaging.body")).value

    admin_session.reload.update!(admin_moderation_generation: admin_session.admin_moderation_generation + 1)
    conversation.messages.create!(author: @recipient, body: "Interdit après révocation", idempotency_key: "revoked-support",
      published_at: Time.current)
    assert_text I18n.t("messaging.refresh.denied"), wait: 5
    assert_no_text "Premier message privé"
    assert_no_text "Interdit après révocation"
    assert_no_button I18n.t("messaging.send")
  end

  private
    def wait_for_cable
      assert_selector "[data-controller~='conversation-refresh']"
      Timeout.timeout(5) do
        sleep 0.05 until page.evaluate_script(<<~JS)
          (() => {
            const controller = window.Stimulus.getControllerForElementAndIdentifier(
              document.querySelector("[data-controller~='conversation-refresh']"), "conversation-refresh")
            return controller?.cableConnected === true && !controller.request && !controller.pendingRefresh
          })()
        JS
      end
    end

    def create_shop_conversation
      @author.update!(seller: true)
      application = SellerApplication.create!(user: @author, status: "accepted")
      @shop = Shop.create!(user: @author, seller_application: application, name: "Boutique test")
      @staff = User.create!(email_address: "mobile-messages-staff@example.com", password: "password",
        email_verified_at: Time.current)
      ActsAsTenant.with_tenant(@shop) do
        @membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
        @membership.permissions.create!(permission: "messaging", granted_by: @author, granted_at: Time.current)
      end
      Current.session = @author.sessions.create!
      ConversationWorkflow.create!(actor: @author, scope_kind: "shop", shop: @shop,
        recipient: @recipient, subject: "Conversation boutique")
    ensure
      Current.reset
    end

    def login_as(user)
      visit new_session_path
      fill_in "Adresse e-mail", with: user.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_button I18n.t("navigation.sign_out")
    end

    def refresh_conversation
      page.execute_script(<<~JS)
        window.Stimulus.getControllerForElementAndIdentifier(
          document.querySelector("[data-controller~='conversation-refresh']"), "conversation-refresh"
        ).requestRefresh()
      JS
    end
end
