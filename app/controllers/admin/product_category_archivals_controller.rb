module Admin
  class ProductCategoryArchivalsController < ApplicationController
    def create
      category = policy_scope(ProductCategory, policy_scope_class: AdminProductCategoryPolicy::Scope).find(params[:product_category_id])
      authorize category, :archive?, policy_class: AdminProductCategoryPolicy
      ProductCategoryManagement.archive!(actor: Current.user, category:, reason: params.require(:archival).permit(:reason)[:reason])
      redirect_to admin_product_categories_path, notice: t("admin_categories.archived")
    rescue ProductCategoryManagement::Invalid, ActiveRecord::RecordInvalid
      redirect_to admin_product_categories_path, alert: t("admin_categories.invalid")
    rescue ProductCategoryManagement::JournalFailure
      render plain: t("admin_categories.journal_unavailable"), status: :service_unavailable
    end
  end
end
