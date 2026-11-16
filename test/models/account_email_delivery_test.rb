require "test_helper"

# == Schema Information
#
# Table name: account_email_deliveries
#
#  id         :bigint           not null, primary key
#  purpose    :string           not null
#  created_at :datetime         not null
#  user_id    :bigint           not null
#
# Indexes
#
#  index_account_email_deliveries_for_rate_limit  (user_id,purpose,created_at)
#  index_account_email_deliveries_on_user_id      (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class AccountEmailDeliveryTest < ActiveSupport::TestCase
  test "each account and purpose is limited to one send per minute and five per 24 hours" do
    user = users(:one)
    start = Time.current

    assert AccountEmailDelivery.reserve!(user: user, purpose: "password_reset", at: start)
    assert_not AccountEmailDelivery.reserve!(user: user, purpose: "password_reset", at: start + 30.seconds)
    assert AccountEmailDelivery.reserve!(user: user, purpose: "password_reset", at: start + 1.minute)
    assert AccountEmailDelivery.reserve!(user: user, purpose: "password_reset", at: start + 2.minutes)
    assert AccountEmailDelivery.reserve!(user: user, purpose: "password_reset", at: start + 3.minutes)
    assert AccountEmailDelivery.reserve!(user: user, purpose: "password_reset", at: start + 4.minutes)
    assert_not AccountEmailDelivery.reserve!(user: user, purpose: "password_reset", at: start + 5.minutes)
    assert AccountEmailDelivery.reserve!(user: user, purpose: "email_change", at: start + 5.minutes)
    assert AccountEmailDelivery.reserve!(user: user, purpose: "password_reset", at: start + 24.hours + 1.second)
  end
end
