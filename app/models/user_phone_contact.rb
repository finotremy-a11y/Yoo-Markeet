# == Schema Information
#
# Table name: user_phone_contacts
#
#  id                   :bigint           not null, primary key
#  phone_number         :text             not null
#  revision             :integer          default(1), not null
#  sms_consent_at       :datetime
#  sms_consent_revision :integer
#  verified_at          :datetime
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  user_id              :bigint           not null
#
# Indexes
#
#  index_user_phone_contacts_on_user_id  (user_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class UserPhoneContact < ApplicationRecord
  belongs_to :user
  has_many :sms_attempts, dependent: :restrict_with_exception

  encrypts :phone_number

  validates :phone_number, format: { with: /\A\+[1-9][0-9]{1,14}\z/ }
  validates :revision, numericality: { only_integer: true, greater_than: 0 }

  def masked_number
    "•••• #{phone_number.last(4)}"
  end
end
