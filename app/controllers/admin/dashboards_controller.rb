module Admin
  class DashboardsController < ApplicationController
    around_action :without_tenant

    def show
      authorize :platform_dashboard, :show?, policy_class: PlatformDashboardPolicy
      response.headers["Cache-Control"] = "private, no-store"
      @application_counts = policy_scope(SellerApplication)
        .where(status: %w[under_review changes_requested]).group(:status).count
      @open_shop_count = Shop.where(closed_at: nil).count
      @closed_shop_count = Shop.where.not(closed_at: nil).count
      @account_counts = User.group(account_state).count
      @product_report_count = policy_scope(ProductReport).where(closed_at: nil).count
      @suspended_product_count = policy_scope(Product).where(moderation_status: "suspended").count
      @active_category_count = policy_scope(ProductCategory, policy_scope_class: AdminProductCategoryPolicy::Scope).active.count
      reviews = policy_scope(ProductModerationReview)
      @review_counts = reviews.where(status: %w[received in_review waiting_for_information]).group(:status).count
      @overdue_review_count = reviews.decision_overdue.count
      @message_report_count = policy_scope(MessageReport).where(status: "open").count
    end

    private
      def account_state
        Arel.sql(
          "CASE WHEN account_closed_at IS NOT NULL THEN 'closed' " \
          "WHEN moderation_suspended_at IS NOT NULL THEN 'suspended' ELSE 'active' END"
        )
      end

      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end
