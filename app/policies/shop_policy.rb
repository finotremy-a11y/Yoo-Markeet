class ShopPolicy < ApplicationPolicy
  def create?
    user&.active? && user.seller? && record.user_id == user.id &&
      record.seller_application&.user_id == user.id && record.seller_application.accepted? && !Shop.exists?(user_id: user.id)
  end

  def show?
    owner?
  end

  def update?
    owner? && user.seller? && record.closed_at.nil?
  end

  def close?
    update?
  end

  private
    def owner?
      user&.active? && record.user_id == user.id
    end
end
