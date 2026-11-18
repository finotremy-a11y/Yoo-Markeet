class UserPhoneContact < ApplicationRecord
  belongs_to :user

  encrypts :phone_number

  validates :phone_number, format: { with: /\A\+[1-9][0-9]{1,14}\z/ }
  validates :revision, numericality: { only_integer: true, greater_than: 0 }

  def masked_number
    "•••• #{phone_number.last(4)}"
  end
end
