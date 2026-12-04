class SellerProfessionalCustomerExportPolicy < ApplicationPolicy
  def create?
    access = Current.shop_access
    user&.active? && record.closed_at.nil? && access&.user&.id == user.id && access.shop.id == record.id &&
      access.allows?(:exports) && access.allows?(:professional_customers) &&
      ProfessionalCustomerPolicy.new(user, ProfessionalCustomer.new(shop: record)).show?
  end

  def show?
    create?
  end
end
