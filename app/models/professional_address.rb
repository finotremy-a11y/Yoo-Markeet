# == Schema Information
#
# Table name: professional_addresses
#
#  id                       :bigint           not null, primary key
#  address                  :text             not null
#  archived_at              :datetime
#  instructions             :text             default(""), not null
#  purpose                  :string           not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  professional_customer_id :bigint           not null
#  shop_id                  :bigint           not null
#
# Indexes
#
#  idx_on_professional_customer_id_archived_at_50db7b05d5    (professional_customer_id,archived_at)
#  index_professional_addresses_identity                     (id,shop_id,professional_customer_id) UNIQUE
#  index_professional_addresses_on_professional_customer_id  (professional_customer_id)
#  index_professional_addresses_on_shop_id                   (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([professional_customer_id, shop_id] => professional_customers[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
class ProfessionalAddress < ApplicationRecord
  include ProfessionalRecord

  validates :purpose, inclusion: { in: %w[delivery billing] }
  validates :address, presence: true, length: { maximum: 2000 }
  validates :instructions, length: { maximum: 2000 }
end
