# == Schema Information
#
# Table name: professional_customers
#
#  id               :bigint           not null, primary key
#  archived_at      :datetime
#  commercial_terms :text             default(""), not null
#  instructions     :text             default(""), not null
#  name             :string           not null
#  payment_terms    :text             default(""), not null
#  reference        :string
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  shop_id          :bigint           not null
#
# Indexes
#
#  index_professional_customers_on_id_and_shop_id           (id,shop_id) UNIQUE
#  index_professional_customers_on_shop_id                  (shop_id)
#  index_professional_customers_on_shop_id_and_archived_at  (shop_id,archived_at)
#
# Foreign Keys
#
#  fk_rails_...  (shop_id => shops.id)
#
class ProfessionalCustomer < ApplicationRecord
  acts_as_tenant :shop

  has_many :professional_contacts, dependent: :restrict_with_error
  has_many :professional_addresses, dependent: :restrict_with_error
  has_many :professional_customer_accesses, dependent: :restrict_with_error
  has_many :professional_customer_events, dependent: :restrict_with_error

  validates :name, presence: true, length: { maximum: 200 }
  validates :reference, length: { maximum: 100 }
  validates :commercial_terms, :payment_terms, :instructions, length: { maximum: 2000 }
  after_save :record_change

  scope :available, -> { where(archived_at: nil) }

  private
    def record_change
      fields = saved_changes.keys - %w[created_at updated_at]
      return if fields.empty?

      professional_customer_events.create!(shop: shop, actor_id: Current.user&.id,
        record_type: self.class.name, record_id: id, action: previously_new_record? ? "create" : "update", changed_fields: fields)
    end
end
