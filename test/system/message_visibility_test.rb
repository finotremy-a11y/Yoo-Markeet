require "application_system_test_case"

class MessageVisibilitySystemTest < ApplicationSystemTestCase
  setup do
    @author = User.create!(email_address: "visibility-author@example.com", password: "password", email_verified_at: Time.current)
    @reader = User.create!(email_address: "visibility-reader@example.com", password: "password", email_verified_at: Time.current)
    Current.session = @author.sessions.create!
    @conversation = ConversationWorkflow.create!(actor: @author, scope_kind: "direct", recipient: @reader, subject: "Visibilité")
    page.driver.browser.manage.window.resize_to(375, 812)
  end

  teardown do
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
  end

  test "only visible text in an active window is marked after one second and remains accessible" do
    unseen = publish("Message hors écran", "unseen")
    publish(("Séparation longue\n" * 150), "spacer")
    visible = publish("Texte visible au clavier", "visible")
    sign_in
    visit conversation_path(@conversation)
    set_focus(false)
    scroll_to(visible)
    sleep 1.2
    assert_nil notice(visible).reload.read_at

    set_focus(true)
    sleep 0.6
    assert_nil notice(visible).reload.read_at
    set_focus(false)
    sleep 0.6
    set_focus(true)
    sleep 0.5
    assert_nil notice(visible).reload.read_at
    wait_until_read(visible)
    assert_nil notice(unseen).reload.read_at
    page.driver.browser.action.send_keys(:tab).perform
    assert page.evaluate_script("document.activeElement !== document.body")
    tree = page.driver.browser.execute_cdp("Accessibility.getFullAXTree")
    assert tree.fetch("nodes").any? { |node| node.dig("name", "value") == "Texte visible au clavier" && !node["ignored"] }
    assert_selector "[data-message-visibility-target='status'][aria-live='polite']", visible: :all
  end

  test "a long message needs half the screen and an inactive tab never counts" do
    long = publish(("Long message de test\n" * 200), "long")
    sign_in
    visit conversation_path(@conversation)
    set_focus(false)
    page.execute_script(<<~JS, long.id)
      const element = document.querySelector(`[data-message-visibility-id="${arguments[0]}"]`)
      const top = element.getBoundingClientRect().top + window.scrollY
      window.scrollTo(0, top - window.innerHeight * 0.51)
    JS
    set_focus(true)
    assert_not visible?(long)
    sleep 1.2
    assert_nil notice(long).reload.read_at

    page.execute_script(<<~JS, long.id)
      Object.defineProperty(document, "hidden", { configurable: true, get: () => true })
      document.dispatchEvent(new Event("visibilitychange"))
      const element = document.querySelector(`[data-message-visibility-id="${arguments[0]}"]`)
      const top = element.getBoundingClientRect().top + window.scrollY
      window.scrollTo(0, top - window.innerHeight * 0.49)
    JS
    sleep 1.2
    assert_nil notice(long).reload.read_at
    page.execute_script('delete document.hidden; document.dispatchEvent(new Event("visibilitychange"))')
    assert visible?(long)
    wait_until_read(long)
  end

  test "network failure does not mark a message and a confirmed revocation hides the conversation" do
    message = publish("Texte soumis aux droits", "network")
    sign_in
    visit conversation_path(@conversation)
    set_focus(false)
    scroll_to(message)
    page.execute_script(<<~JS)
      window.visibilityOriginalFetch = window.fetch
      window.fetch = (url, options) => options?.method === "POST" ?
        Promise.reject(new Error("offline")) : window.visibilityOriginalFetch(url, options)
    JS
    set_focus(true)
    assert_text I18n.t("messaging.visibility.error"), wait: 5
    assert_nil notice(message).reload.read_at

    set_focus(false)
    page.execute_script(<<~JS)
      window.fetch = window.visibilityOriginalFetch
      const element = document.querySelector("[data-controller~='message-visibility']")
      const controller = window.Stimulus.getControllerForElementAndIdentifier(element, "message-visibility")
      clearTimeout(controller.retryTimer)
      controller.retryTimer = null
    JS
    set_focus(true)
    wait_until_read(message)
    assert_no_text I18n.t("messaging.visibility.error")

    set_focus(false)
    revoked_message = publish("Texte après retrait", "revoked")
    visit conversation_path(@conversation)
    set_focus(false)
    scroll_to(revoked_message)
    @conversation.conversation_participants.find_by!(user: @reader).update!(revoked_at: Time.current)
    set_focus(true)
    assert_text I18n.t("messaging.refresh.denied"), wait: 5
    assert_no_text "Texte après retrait"
    assert_nil notice(revoked_message).reload.read_at
  end

  test "pausing acknowledgments preserves unread messages and the draft without reporting revocation" do
    previous = Rails.configuration.x.message_visibility_read_mode
    message = publish("Message pendant la pause", "paused")
    sign_in
    visit conversation_path(@conversation)
    set_focus(false)
    assert_nil notice(message).reload.read_at
    fill_in I18n.t("messaging.body"), with: "Brouillon conservé"
    Timeout.timeout(5) do
      sleep 0.05 until page.evaluate_script(<<~JS)
        (() => {
          const root = document.querySelector("[data-controller~='conversation-refresh']")
          const controller = window.Stimulus.getControllerForElementAndIdentifier(root, "conversation-refresh")
          return controller?.cableConnected && !controller.request
        })()
      JS
    end
    scroll_to(message)
    Rails.configuration.x.message_visibility_read_mode = "paused"
    set_focus(true)
    assert visible?(message)
    assert_text I18n.t("messaging.visibility.error"), wait: 5
    assert_no_text I18n.t("messaging.refresh.denied")
    assert_equal "Brouillon conservé", find_field(I18n.t("messaging.body")).value
    assert_nil notice(message).reload.read_at

    visit conversation_path(@conversation)
    assert_text I18n.t("messaging.visibility.paused")
    assert_nil notice(message).reload.read_at
  ensure
    Rails.configuration.x.message_visibility_read_mode = previous
  end

  test "a message hidden before acknowledgment refreshes without discarding the conversation draft" do
    message = publish("Message retiré", "hidden")
    sign_in
    visit conversation_path(@conversation)
    set_focus(false)
    fill_in I18n.t("messaging.body"), with: "Brouillon à conserver"
    scroll_to(message)
    Timeout.timeout(5) do
      sleep 0.05 until page.evaluate_script(<<~JS)
        (() => {
          const root = document.querySelector("[data-controller~='conversation-refresh']")
          const controller = window.Stimulus.getControllerForElementAndIdentifier(root, "conversation-refresh")
          return controller?.cableConnected && !controller.request
        })()
      JS
    end
    page.execute_script(<<~JS)
      const root = document.querySelector("[data-controller~='conversation-refresh']")
      window.Stimulus.getControllerForElementAndIdentifier(root, "conversation-refresh").consumer.disconnect()
    JS
    Timeout.timeout(5) do
      sleep 0.05 while page.evaluate_script(<<~JS)
        (() => {
          const root = document.querySelector("[data-controller~='conversation-refresh']")
          const controller = window.Stimulus.getControllerForElementAndIdentifier(root, "conversation-refresh")
          return controller.cableConnected || controller.request
        })()
      JS
    end
    message.update!(status: "hidden")
    set_focus(true)
    assert_no_text "Message retiré", wait: 5
    assert_equal "Brouillon à conserver", find_field(I18n.t("messaging.body")).value
    assert_no_text I18n.t("messaging.refresh.denied")
    assert_nil notice(message).reload.read_at
  end

  private
    def publish(body, key)
      Current.session = @author.sessions.first
      MessageWorkflow.publish!(actor: @author, conversation: @conversation, body:, idempotency_key: key)
    ensure
      Current.reset
    end

    def notice(message)
      source = MessageNotification.find_by!(message:, recipient: @reader)
      PersonalNotification.find_by!(user: @reader, message_notification: source)
    end

    def sign_in
      visit new_session_path
      fill_in "Adresse e-mail", with: @reader.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_button I18n.t("navigation.sign_out")
    end

    def set_focus(active)
      page.execute_script(<<~JS, active)
        document.hasFocus = () => arguments[0]
        window.dispatchEvent(new Event(arguments[0] ? "focus" : "blur"))
      JS
    end

    def scroll_to(message)
      page.execute_script(<<~JS, message.id)
        document.querySelector(`[data-message-visibility-id="${arguments[0]}"]`).scrollIntoView({ block: "center" })
      JS
    end

    def visible?(message)
      page.evaluate_script(<<~JS, message.id)
        (() => {
          const root = document.querySelector("[data-controller~='message-visibility']")
          const controller = window.Stimulus.getControllerForElementAndIdentifier(root, "message-visibility")
          return controller.visible(document.querySelector(`[data-message-visibility-id="${arguments[0]}"]`))
        })()
      JS
    end

    def wait_until_read(message)
      Timeout.timeout(6) { sleep 0.05 until notice(message).reload.read_at }
    end
end
