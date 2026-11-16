# == Schema Information
#
# Table name: webauthn_credentials
#
#  id            :bigint           not null, primary key
#  last_used_at  :datetime
#  name          :string           not null
#  public_key    :text             not null
#  sign_count    :bigint           default(0), not null
#  transports    :jsonb            not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  credential_id :string           not null
#  user_id       :bigint           not null
#
# Indexes
#
#  index_webauthn_credentials_on_credential_id           (credential_id) UNIQUE
#  index_webauthn_credentials_on_user_id                 (user_id)
#  index_webauthn_credentials_on_user_id_and_created_at  (user_id,created_at)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class WebauthnCredential < ApplicationRecord
  belongs_to :user

  validates :credential_id, :public_key, :name, presence: true
  validates :credential_id, uniqueness: true
  validates :name, length: { maximum: 60 }
end
