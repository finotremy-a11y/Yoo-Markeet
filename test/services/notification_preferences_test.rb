require "test_helper"

class NotificationPreferencesTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @session = @user.sessions.create!
    Current.session = @session
  end

  teardown { Current.reset }

  test "defaults are limited to direct message emails and do not recognize essential as an optional category" do
    assert NotificationPreferences.enabled?(user: @user, category: :direct_messages, channel: :email)
    NotificationPreference::CHANNELS_BY_CATEGORY.each do |category, channels|
      channels.each do |channel|
        next if category == "direct_messages" && channel == "email"
        assert_not NotificationPreferences.enabled?(user: @user, category:, channel:)
      end
    end
    assert_raises(NotificationPreferences::InvalidPreference) do
      NotificationPreferences.enabled?(user: @user, category: "essential", channel: "email")
    end
    assert_raises(NotificationPreferences::InvalidPreference) do
      NotificationPreferences.update!(actor: @user, category: "promotions", channel: "sms", enabled: true)
    end
  end

  test "legacy promotional email is imported once with its original date and withdrawal remains effective" do
    consent_at = 3.months.ago.change(usec: 0)
    @user.update!(promotional_emails_enabled: true, promotional_consent_at: consent_at)
    assert NotificationPreferences.enabled?(user: @user, category: "promotions", channel: "email")
    assert_not NotificationPreferences.enabled?(user: @user, category: "promotions", channel: "app")

    NotificationPreferences.update!(actor: @user, category: "promotions", channel: "email", enabled: false)
    preference = NotificationPreference.find_by!(user: @user, category: "promotions", channel: "email")
    events = preference.notification_preference_events.order(:revision).to_a
    assert_equal [ "legacy_email", "user" ], events.map(&:origin)
    assert_equal consent_at, events.first.occurred_at
    assert_nil events.first.previous_enabled
    assert_equal [ true, false ], events.map(&:enabled)
    assert_not NotificationPreferences.enabled?(user: @user, category: "promotions", channel: "email")
    NotificationPreferences.update!(actor: @user, category: "promotions", channel: "email", enabled: false)
    assert_equal 2, preference.notification_preference_events.count
    assert_not events.first.update(enabled: false)
    assert_not events.first.destroy
  end

  test "first change of any preference preserves eligible legacy consent" do
    consent_at = 1.month.ago.change(usec: 0)
    @user.update!(promotional_emails_enabled: true, promotional_consent_at: consent_at)
    NotificationPreferences.update!(actor: @user, category: "shop_news", channel: "app", enabled: true)
    event = NotificationPreferenceEvent.find_by!(user: @user, origin: "legacy_email")
    assert_equal consent_at, event.occurred_at
    assert_equal "promotions", event.notification_preference.category
  end

  test "current persisted session and active account are required for changes" do
    other = users(:two)
    assert_raises(Pundit::NotAuthorizedError) do
      NotificationPreferences.update!(actor: other, category: "shop_news", channel: "email", enabled: true)
    end
    @session.destroy!
    assert_raises(Pundit::NotAuthorizedError) do
      NotificationPreferences.update!(actor: @user, category: "shop_news", channel: "email", enabled: true)
    end
    Current.session = @user.sessions.create!(created_at: 31.days.ago)
    assert_raises(Pundit::NotAuthorizedError) do
      NotificationPreferences.update!(actor: @user, category: "shop_news", channel: "email", enabled: true)
    end
  end

  test "SMS consent cannot be recorded without a verified phone and email promotions require verification" do
    assert_raises(NotificationPreferences::InvalidPreference) do
      NotificationPreferences.update!(actor: @user, category: "urgent_delivery_sms", channel: "sms", enabled: true)
    end
    @user.update!(email_verified_at: nil)
    assert_raises(NotificationPreferences::InvalidPreference) do
      NotificationPreferences.update!(actor: @user, category: "promotions", channel: "email", enabled: true)
    end
    assert_empty NotificationPreference.where(user: @user)
  end

  test "strict booleans and channel choices are enforced" do
    assert_raises(NotificationPreferences::InvalidPreference) do
      NotificationPreferences.update!(actor: @user, category: "shop_news", channel: "app", enabled: "false")
    end
    assert_empty NotificationPreference.where(user: @user)
  end

  test "legacy withdrawal fails closed even when a preference was previously enabled" do
    NotificationPreferences.update!(actor: @user, category: "promotions", channel: "email", enabled: true)
    @user.reload.update!(promotional_emails_enabled: false, promotional_consent_at: nil)
    assert_not @user.eligible_for_promotional_email?
    assert_not NotificationPreferences.enabled?(user: @user, category: "promotions", channel: "email")
    NotificationPreferences.update!(actor: @user, category: "promotions", channel: "email", enabled: true)
    assert @user.reload.eligible_for_promotional_email?
    assert_equal [ false, false ], NotificationPreferenceEvent.where(user: @user).order(:revision).pluck(:previous_enabled)
  end
end
