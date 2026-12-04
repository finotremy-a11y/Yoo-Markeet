class ProductCodeCorrectionPolicy < ApplicationPolicy
  def create?
    Rails.configuration.x.product_code_correction_enabled &&
      user&.active? && user.seller? && Current.session&.user_id == user.id &&
      ActsAsTenant.current_tenant&.id == record.shop_id &&
      selected_owner?(record.shop) && record.shop.closed_at.nil? && record.code.present?
  end

  def new?
    create?
  end
end
