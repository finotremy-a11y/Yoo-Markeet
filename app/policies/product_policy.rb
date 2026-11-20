class ProductPolicy < ApplicationPolicy
  def index?
    platform_admin?
  end

  def show?
    platform_admin?
  end

  def moderate?
    platform_admin? && record.shop.user_id != user.id
  end

  def create?
    catalog?
  end

  def update?
    catalog?
  end

  def publish?
    catalog?
  end

  def unpublish?
    catalog?
  end

  # Stock levels, movements and thresholds (bloc 13, permission `stock`): never the product sheet or prices.
  def manage_stock?
    owner? || staff_permission?(record.shop, :stock)
  end

  def manage_media?
    owner?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      if user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
        scope.all
      elsif (shop_id = staff_shop_id(:catalog, :stock))
        scope.where(shop_id:)
      else
        scope.joins(:shop).where(shops: { user_id: user&.id, closed_at: nil })
      end
    end
  end

  private
    def platform_admin?
      user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
    end

    def owner?
      user&.active? && user.seller? && record.shop.user_id == user.id && record.shop.closed_at.nil?
    end

    def catalog?
      owner? || staff_permission?(record.shop, :catalog)
    end
end
