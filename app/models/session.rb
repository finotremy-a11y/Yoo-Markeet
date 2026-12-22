# == Schema Information
#
# Table name: sessions
#
#  id                   :bigint           not null, primary key
#  admin_moderation_generation :bigint    default(0), not null
#  last_activity_at     :datetime
#  mfa_verified_at      :datetime
#  restricted           :boolean          default(FALSE), not null
#  shop_context_version :bigint           default(0), not null
#  user_agent           :string
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  selected_shop_id     :bigint
#  user_id              :bigint           not null
#
# Indexes
#
#  index_sessions_on_selected_shop_id  (selected_shop_id)
#  index_sessions_on_user_id           (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (selected_shop_id => shops.id) ON DELETE => nullify
#  fk_rails_...  (user_id => users.id)
#
class Session < ApplicationRecord
  ORDINARY_MAX_AGE = 30.days
  ADMIN_MAX_AGE = 12.hours
  ADMIN_IDLE_TIMEOUT = 30.minutes

  belongs_to :user

  def resume!(at: Time.current, track_activity: true)
    with_lock do
      ShopSelection.verify_locked_context!(self)
      last_activity = last_activity_at || created_at
      expired = if user.platform_admin?
        created_at <= at - ADMIN_MAX_AGE || last_activity <= at - ADMIN_IDLE_TIMEOUT || mfa_verified_at.nil?
      else
        created_at <= at - ORDINARY_MAX_AGE
      end

      user.reload
      if expired || !user.personal_history_access? || (user.moderation_suspended? && !restricted?)
        destroy!
        false
      else
        update!(last_activity_at: at) if track_activity && user.platform_admin? && at > last_activity
        true
      end
    end
  end
end
