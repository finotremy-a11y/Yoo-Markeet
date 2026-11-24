class ProfessionalCustomerPolicy < ApplicationPolicy
  def create?
    owner?
  end

  def show?
    owner?
  end

  def update?
    owner?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      shops = Shop.where(id: owner_shop_id, closed_at: nil) if user.seller?
      owner_records = shops ? scope.where(shop_id: shops.select(:id)) : scope.none
      staff_shop = staff_shop_id("professional_customers")
      staff_shop ? owner_records.or(scope.where(shop_id: staff_shop)) : owner_records
    end
  end

  private
    def owner?
      return true if user&.active? && user.seller? && selected_owner?(record.shop) && record.shop.closed_at.nil?

      access = ShopAccess.resolve(user:)
      access&.staff? && access.shop.id == record.shop_id && access.allows?("professional_customers")
    end
end
