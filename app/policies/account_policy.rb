class AccountPolicy < ApplicationPolicy
  def show?
    owner?
  end

  def update?
    owner?
  end

  def destroy?
    owner? && !record.platform_admin? && !record.seller?
  end

  private
    def owner?
      user == record && record.active?
    end
end
