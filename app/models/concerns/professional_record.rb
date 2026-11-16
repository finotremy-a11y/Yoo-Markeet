module ProfessionalRecord
  extend ActiveSupport::Concern

  included do
    acts_as_tenant :shop
    belongs_to :professional_customer
    validate :customer_matches_shop
    validate :identity_is_unchanged, on: :update
    after_save :record_professional_change
  end

  private
    def identity_is_unchanged
      errors.add(:base, :invalid) if (changes_to_save.keys & %w[shop_id professional_customer_id user_id]).any?
    end

    def customer_matches_shop
      errors.add(:professional_customer, :invalid) unless professional_customer && professional_customer.shop_id == shop_id
    end

    def record_professional_change
      fields = saved_changes.keys - %w[created_at updated_at]
      return if fields.empty?

      ProfessionalCustomerEvent.create!(shop: shop, professional_customer: professional_customer,
        actor_id: Current.user&.id, record_type: self.class.name, record_id: id,
        action: previously_new_record? ? "create" : "update", changed_fields: fields)
    end
end
