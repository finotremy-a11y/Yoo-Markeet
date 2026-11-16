class PublicProductPolicy < ApplicationPolicy
  def show?
    record.published? && record.moderation_status != "suspended" && record.shop.closed_at.nil?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.visible_in_catalog
    end
  end
end
