# == Schema Information
#
# Table name: professional_customer_events
#
#  id                       :bigint           not null, primary key
#  action                   :string           not null
#  changed_fields           :jsonb            not null
#  record_type              :string           not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  actor_id                 :bigint
#  professional_customer_id :bigint           not null
#  record_id                :bigint           not null
#  shop_id                  :bigint           not null
#
# Indexes
#
#  index_professional_customer_events_on_actor_id  (actor_id)
#  index_professional_customer_events_on_shop_id   (shop_id)
#  index_professional_events_customer_time         (professional_customer_id,created_at)
#
# Foreign Keys
#
#  fk_rails_...  ([professional_customer_id, shop_id] => professional_customers[id, shop_id])
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class ProfessionalCustomerEvent < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :professional_customer
  belongs_to :actor, class_name: "User", optional: true
  validates :record_type, :record_id, :action, :changed_fields, presence: true
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
