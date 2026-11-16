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
