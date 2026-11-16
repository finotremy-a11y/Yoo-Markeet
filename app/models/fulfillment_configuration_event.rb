# == Schema Information
#
# Table name: fulfillment_configuration_events
#
#  id             :bigint           not null, primary key
#  changed_fields :jsonb            not null
#  record_type    :string           not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  record_id      :bigint           not null
#  shop_id        :bigint           not null
#
# Indexes
#
#  index_fulfillment_configuration_events_on_shop_id  (shop_id)
#  index_fulfillment_configuration_events_record      (shop_id,record_type,record_id)
#
# Foreign Keys
#
#  fk_rails_...  (shop_id => shops.id)
#
class FulfillmentConfigurationEvent < ApplicationRecord
  acts_as_tenant :shop

  validates :record_type, inclusion: { in: %w[FulfillmentPoint FulfillmentSlot] }
  validates :record_id, :changed_fields, presence: true
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
