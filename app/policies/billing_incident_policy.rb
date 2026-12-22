class BillingIncidentPolicy < ApplicationPolicy
  def review?
    BillingFeature.enabled? && record.kind == "eligibility_expired" && record.readable_by?(user) &&
      selected_owner?(record.shop) && record.billing_email_delivery.present? &&
      BillingDocumentPolicy.new(user, record.billing_email_delivery.billing_document).retry_simulation?
  end

  def reconcile?
    BillingFeature.enabled? && %w[job_failed delivery_uncertain].include?(record.kind) && record.readable_by?(user) &&
      selected_owner?(record.shop) && record.billing_email_delivery.present? &&
      BillingDocumentPolicy.new(user, record.billing_email_delivery.billing_document).retry_simulation?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless BillingFeature.enabled? && user&.active? && user.seller?

      scope.where(shop_id: owner_shop_id)
    end
  end
end
