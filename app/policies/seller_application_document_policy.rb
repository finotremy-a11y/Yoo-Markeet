class SellerApplicationDocumentPolicy < ApplicationPolicy
  def show?
    record.clean? && (owner? || platform_admin?)
  end

  def create?
    owner? && editable_application?
  end

  def destroy?
    owner? && editable_application?
  end

  def replace?
    application = record.seller_application_version.seller_application
    owner? && record.clean? && record.replaces_document_id.nil? && application.accepted? && application.shop&.closed_at.nil?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      if user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
        scope.joins(seller_application_version: :seller_application)
      else
        scope.joins(seller_application_version: :seller_application).where(seller_applications: { user_id: user&.id })
      end
    end
  end

  private
    def owner?
      user && record.seller_application_version.seller_application.user_id == user.id && user.active?
    end

    def platform_admin?
      user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
    end

    def editable_application?
      application = record.seller_application_version.seller_application
      application.draft? || application.changes_requested? || application.rejected?
    end
end
