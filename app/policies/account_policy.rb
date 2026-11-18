class AccountPolicy < ApplicationPolicy
  def show?
    user == record && record.personal_history_access?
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
