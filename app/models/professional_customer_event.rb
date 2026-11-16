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
