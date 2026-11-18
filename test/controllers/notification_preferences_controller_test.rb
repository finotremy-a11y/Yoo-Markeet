require "test_helper"

class NotificationPreferencesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
  end

  test "user can change only their own optional preference" do
    get notification_preferences_path
    assert_response :success
    assert_select "h1", "Préférences de notification"

    patch notification_preferences_path, params: { notification_preference: {
      user_id: users(:two).id, category: "shop_news", channel: "email", enabled: "1"
    } }
    assert_redirected_to notification_preferences_path
    assert NotificationPreferences.enabled?(user: @user, category: "shop_news", channel: "email")
    assert_not NotificationPreferences.enabled?(user: users(:two), category: "shop_news", channel: "email")
  end

  test "rejects essential override and malformed boolean without changing preferences" do
    patch notification_preferences_path, params: { notification_preference: {
      category: "essential", channel: "email", enabled: "0"
    } }
    assert_response :unprocessable_entity
    patch notification_preferences_path, params: { notification_preference: {
      category: "shop_news", channel: "email", enabled: "false"
    } }
    assert_response :unprocessable_entity
    assert_empty NotificationPreference.where(user: @user)
  end
end
