require "test_helper"

class AccountsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
  end

  test "account page is limited to the authenticated user" do
    get account_path
    assert_response :success
    assert_select "h1", "Mon compte"
    assert_select 'input[name="account[service_email_notifications]"]', count: 0
    assert_includes response.body, I18n.t("personal_notifications.essential_notice")
  end

  test "profile preferences cannot assign the platform administrator role" do
    patch account_path, params: {
      account: {
        service_email_notifications: "0",
        promotional_emails_enabled: "1",
        platform_admin: "1"
      }
    }

    assert_redirected_to account_path
    @user.reload
    assert_not @user.platform_admin?
    assert @user.service_email_notifications?
    assert @user.promotional_emails_enabled?
    assert_not_nil @user.promotional_consent_at
    assert @user.eligible_for_promotional_email?
  end

  test "unverified account cannot opt in to promotions" do
    sign_out
    unverified_user = User.create!(email_address: "unverified@example.com", password: "password", password_confirmation: "password")
    sign_in_as(unverified_user)

    patch account_path, params: { account: { promotional_emails_enabled: "1" } }

    assert_response :unprocessable_entity
    assert_not unverified_user.reload.promotional_emails_enabled?
    assert_nil unverified_user.promotional_consent_at
  end

  test "account and notification preference forms share promotional email consent and its history" do
    @user.update!(promotional_emails_enabled: true, promotional_consent_at: 1.month.ago)
    original_date = @user.promotional_consent_at
    patch account_path, params: { account: { promotional_emails_enabled: "0" } }
    assert_redirected_to account_path
    assert_not @user.reload.eligible_for_promotional_email?
    assert_not @user.promotional_emails_enabled?
    assert_nil @user.promotional_consent_at
    events = NotificationPreferenceEvent.where(user: @user).order(:revision)
    assert_equal [ "legacy_email", "user" ], events.pluck(:origin)
    assert_equal original_date, events.first.occurred_at

    patch notification_preferences_path, params: { notification_preference: {
      category: "promotions", channel: "email", enabled: "1"
    } }
    assert_redirected_to notification_preferences_path
    assert @user.reload.eligible_for_promotional_email?
    assert @user.promotional_emails_enabled?
    assert @user.promotional_consent_at
    assert_equal 3, events.count

    patch notification_preferences_path, params: { notification_preference: {
      category: "promotions", channel: "email", enabled: "0"
    } }
    assert_redirected_to notification_preferences_path
    assert_not @user.reload.eligible_for_promotional_email?
    assert_not @user.promotional_emails_enabled?
    assert_equal 4, events.count
  end

  test "invalid account update does not persist promotional consent" do
    patch account_path, params: { account: {
      promotional_emails_enabled: "1", new_password: "one", new_password_confirmation: "other",
      current_password: "password"
    } }
    assert_response :unprocessable_entity
    assert_not @user.reload.eligible_for_promotional_email?
    assert_empty NotificationPreference.where(user: @user)
    assert_empty NotificationPreferenceEvent.where(user: @user)
  end

  test "password change revokes all sessions" do
    @user.sessions.create!
    assert_equal 2, @user.sessions.count

    patch account_path, params: {
      account: {
        current_password: "password",
        new_password: "new-password",
        new_password_confirmation: "new-password"
      }
    }

    assert_redirected_to new_session_path
    assert_empty @user.reload.sessions
    assert_predicate cookies[:session_id], :blank?
    assert @user.reload.authenticate("new-password")
  end

  test "account closure anonymizes login, revokes sessions and sends confirmation" do
    old_address = @user.email_address
    perform_enqueued_jobs do
      delete account_path, params: { current_password: "password" }
    end

    assert_redirected_to root_path
    @user.reload
    assert @user.account_closed_at
    assert_match(/\Aclosed-[0-9a-f]+@accounts\.invalid\z/, @user.email_address)
    assert_equal "Compte fermé", @user.account_display_name
    assert_empty @user.reload.sessions
    assert_empty @user.webauthn_credentials
    assert_equal [ old_address ], ActionMailer::Base.deliveries.last.to
  end

  test "account closure removes only its private favorites and follows" do
    seller = users(:two)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Pomme", published: true)
      ProductFavorite.create!(user: @user, product: product)
      ProductFavorite.create!(user: seller, product: product)
      ShopFollow.create!(user: @user)
      ShopFollow.create!(user: seller)
    end

    delete account_path, params: { current_password: "password" }
    assert_redirected_to root_path
    ActsAsTenant.without_tenant do
      assert_not ProductFavorite.exists?(user: @user)
      assert_not ShopFollow.exists?(user: @user)
      assert ProductFavorite.exists?(user: seller)
      assert ShopFollow.exists?(user: seller)
    end
  end

  test "closing a refused application preserves the dossier and evidence until its retention deadline" do
    application = SellerApplication.create!(user: @user, status: "rejected")
    version = application.versions.create!(contact_email: @user.email_address, contact_name: "Camille")
    document = version.documents.create!(
      requirement_name: "Justificatif",
      file: { io: StringIO.new("%PDF-1.4\nevidence"), filename: "proof.pdf", content_type: "application/pdf" }
    )
    decision_at = Time.current
    application.events.create!(event_type: "rejected", reason: "Incomplet", occurred_at: decision_at)

    perform_enqueued_jobs { delete account_path, params: { current_password: "password" } }

    assert_redirected_to root_path
    assert @user.reload.account_closed_at
    assert_equal "Camille", version.reload.contact_name
    assert document.reload.file.attached?
    assert_equal "Incomplet", application.events.find_by!(event_type: "rejected").reason
    RetentionPurgeJob.perform_now(at: decision_at + 12.months - 1.second)
    assert SellerApplication.exists?(application.id)
    perform_enqueued_jobs { RetentionPurgeJob.perform_now(at: decision_at + 12.months) }
    assert_not SellerApplication.exists?(application.id)
    assert_not SellerApplicationDocument.exists?(document.id)
  end

  test "a contestation preserves a refused dossier after closure until the hold is lifted" do
    application = SellerApplication.create!(user: @user, status: "rejected")
    version = application.versions.create!(contact_email: @user.email_address)
    application.events.create!(event_type: "rejected", reason: "Incomplet", occurred_at: 13.months.ago)
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    applicant_session = Current.session
    Current.session = admin.sessions.create!(mfa_verified_at: Time.current)
    hold = RetentionHold.place!(record: application, reason: "Contestation", actor: admin)
    Current.session = applicant_session

    delete account_path, params: { current_password: "password" }
    RetentionPurgeJob.perform_now
    assert @user.reload.account_closed_at
    assert SellerApplication.exists?(application.id)
    assert_equal "one@example.com", version.reload.contact_email

    Current.session = admin.sessions.last
    hold.release!(actor: admin)
    RetentionPurgeJob.perform_now
    assert_not SellerApplication.exists?(application.id)
  end

  test "closure is blocked while an application is under review or accepted" do
    application = SellerApplication.create!(user: @user, status: "under_review")
    version = application.versions.create!(contact_email: @user.email_address)
    document = version.documents.create!(
      requirement_name: "Justificatif",
      file: { io: StringIO.new("%PDF-1.4\nevidence"), filename: "proof.pdf", content_type: "application/pdf" }
    )
    delete account_path, params: { current_password: "password" }
    assert_redirected_to account_path
    assert_nil @user.reload.account_closed_at
    assert_equal I18n.t("flash.accounts.seller_application_closure_blocked"), flash[:alert]
    application.update!(status: "accepted")
    @user.update!(seller: true)
    delete account_path, params: { current_password: "password" }
    assert_nil @user.reload.account_closed_at
    assert_equal "one@example.com", version.reload.contact_email
    assert application.reload.accepted?
    assert document.reload.file.attached?
  end

  test "closing a draft account preserves the application until twelve months after activity" do
    application = SellerApplication.create!(user: @user, status: "draft")
    version = application.versions.create!(contact_email: @user.email_address)
    last_activity = Time.current
    delete account_path, params: { current_password: "password" }

    assert @user.reload.account_closed_at
    assert_equal "one@example.com", version.reload.contact_email
    RetentionPurgeJob.perform_now(at: last_activity + 12.months - 1.second)
    assert SellerApplication.exists?(application.id)
    RetentionPurgeJob.perform_now(at: last_activity + 12.months + 1.second)
    assert_not SellerApplication.exists?(application.id)
  end

  test "closing an account awaiting additional information preserves the dossier and disables editing" do
    application = SellerApplication.create!(user: @user, status: "changes_requested")
    version = application.versions.create!(contact_email: @user.email_address)
    application.events.create!(event_type: "information_requested", reason: "Préciser l'activité", occurred_at: Time.current)

    delete account_path, params: { current_password: "password" }

    assert @user.reload.account_closed_at
    assert_equal "one@example.com", version.reload.contact_email
    assert_nil application.editable_version
    assert_not application.submit_application!(actor: @user)
    assert_equal "Préciser l'activité", application.events.last.reason
  end

  test "an account can close after its shop closes while the accepted decision is preserved" do
    application = SellerApplication.create!(user: @user, status: "accepted")
    @user.update!(seller: true)
    shop = Shop.create!(user: @user, seller_application: application, name: "Ferme")
    version = application.versions.create!(contact_email: @user.email_address)
    decision = application.events.create!(event_type: "accepted", occurred_at: Time.current)

    post close_shop_path, params: { current_password: "password" }
    assert shop.reload.closed_at
    delete account_path, params: { current_password: "password" }
    assert @user.reload.account_closed_at
    assert SellerApplication.exists?(application.id)
    assert SellerApplicationEvent.exists?(decision.id)
    assert_equal "one@example.com", version.reload.contact_email
  end
end
