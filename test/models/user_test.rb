require "test_helper"

# == Schema Information
#
# Table name: users
#
#  id                                  :bigint           not null, primary key
#  account_closed_at                   :datetime
#  email_address                       :string           not null
#  email_change_token_digest           :string
#  email_change_token_expires_at       :datetime
#  email_verification_token_digest     :string
#  email_verification_token_expires_at :datetime
#  email_verified_at                   :datetime
#  moderation_suspended_at             :datetime
#  password_digest                     :string           not null
#  pending_email_address               :string
#  pending_secondary_email_address     :string
#  platform_admin                      :boolean          default(FALSE), not null
#  promotional_consent_at              :datetime
#  promotional_emails_enabled          :boolean          default(FALSE), not null
#  secondary_email_address             :string
#  secondary_email_token_digest        :string
#  secondary_email_token_expires_at    :datetime
#  secondary_email_verified_at         :datetime
#  seller                              :boolean          default(FALSE), not null
#  service_email_notifications         :boolean          default(TRUE), not null
#  unverified_account_expires_at       :datetime
#  webauthn_user_handle                :string
#  created_at                          :datetime         not null
#  updated_at                          :datetime         not null
#  moderation_decision_id              :bigint
#
# Indexes
#
#  index_users_on_email_address                    (email_address) UNIQUE
#  index_users_on_email_change_token_digest        (email_change_token_digest) UNIQUE WHERE (email_change_token_digest IS NOT NULL)
#  index_users_on_email_verification_token_digest  (email_verification_token_digest) UNIQUE WHERE (email_verification_token_digest IS NOT NULL)
#  index_users_on_moderation_decision_id           (moderation_decision_id)
#  index_users_on_pending_email_address            (pending_email_address) UNIQUE WHERE (pending_email_address IS NOT NULL)
#  index_users_on_platform_admin                   (platform_admin) UNIQUE WHERE (platform_admin = true)
#  index_users_on_secondary_email_token_digest     (secondary_email_token_digest) UNIQUE WHERE (secondary_email_token_digest IS NOT NULL)
#  index_users_on_seller                           (seller)
#  index_users_on_unverified_account_expires_at    (unverified_account_expires_at)
#  index_users_on_webauthn_user_handle             (webauthn_user_handle) UNIQUE WHERE (webauthn_user_handle IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (moderation_decision_id => communication_moderation_events.id)
#
class UserTest < ActiveSupport::TestCase
  test "downcases and strips email addresses" do
    user = User.new(email_address: " DOWNCASED@EXAMPLE.COM ")
    assert_equal "downcased@example.com", user.email_address
  end

  test "new accounts receive a fixed 30 day verification deadline" do
    user = User.create!(email_address: "new-user@example.com", password: "password", password_confirmation: "password")

    assert_in_delta 30.days.from_now.to_i, user.unverified_account_expires_at.to_i, 5
  end

  test "promotional email requires verified address and explicit consent" do
    user = users(:one)
    user.update!(promotional_emails_enabled: true, promotional_consent_at: Time.current)
    assert user.eligible_for_promotional_email?

    user.update!(promotional_emails_enabled: false, promotional_consent_at: nil)
    assert_not user.eligible_for_promotional_email?

    unverified = User.new(
      email_address: "unverified-promotion@example.com",
      password: "password",
      password_confirmation: "password",
      promotional_emails_enabled: true,
      promotional_consent_at: Time.current
    )
    assert_not unverified.valid?
  end

  test "secondary address is only included in alerts after verification and never becomes the login address" do
    user = users(:one)
    user.update!(
      secondary_email_address: "alerts@example.net",
      pending_secondary_email_address: nil,
      secondary_email_verified_at: nil
    )
    assert_equal [ user.email_address ], user.alert_email_addresses
    assert_nil User.find_by(email_address: "alerts@example.net")

    user.update!(secondary_email_verified_at: Time.current)
    assert_equal [ user.email_address, "alerts@example.net" ], user.alert_email_addresses
  end

  test "closed account uses a neutral display name and has no alert addresses" do
    user = users(:one)
    user.update!(account_closed_at: Time.current)

    assert_equal "Compte fermé", user.account_display_name
    assert_empty user.alert_email_addresses
  end

  test "the four actions reserved to verified addresses are blocked until verification" do
    user = User.create!(email_address: "gated@example.com", password: "password", password_confirmation: "password")

    assert_equal %i[order apply_as_seller administer_group accept_invitation manage_staff], User::VERIFICATION_REQUIRED_ACTIONS
    User::VERIFICATION_REQUIRED_ACTIONS.each do |action|
      assert_not user.may_perform?(action), "#{action} must be blocked before verification"
    end

    user.update!(email_verified_at: Time.current, unverified_account_expires_at: nil)
    User::VERIFICATION_REQUIRED_ACTIONS.each do |action|
      assert user.may_perform?(action), "#{action} must be allowed after verification"
    end

    user.update!(account_closed_at: Time.current)
    assert_not user.may_perform?(:order)
    assert_raises(ArgumentError) { user.may_perform?(:browse_catalog) }
  end
end
