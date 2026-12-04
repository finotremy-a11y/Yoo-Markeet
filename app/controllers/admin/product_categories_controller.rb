module Admin
  class ProductCategoriesController < ApplicationController
    before_action :no_store

    def index
      authorize ProductCategory, :index?, policy_class: AdminProductCategoryPolicy
      @pagy, @categories = pagy(:offset, policy_scope(ProductCategory, policy_scope_class: AdminProductCategoryPolicy::Scope).order(:name, :id))
    end

    def create
      authorize ProductCategory, :create?, policy_class: AdminProductCategoryPolicy
      ProductCategoryManagement.create!(actor: Current.user, name: category_params[:name], reason: category_params[:reason])
      redirect_to admin_product_categories_path, notice: t("admin_categories.created")
    rescue ProductCategoryManagement::Invalid, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
      redirect_to admin_product_categories_path, alert: t("admin_categories.invalid")
    rescue ProductCategoryManagement::JournalFailure
      render plain: t("admin_categories.journal_unavailable"), status: :service_unavailable
    end

    def update
      category = policy_scope(ProductCategory, policy_scope_class: AdminProductCategoryPolicy::Scope).find(params[:id])
      authorize category, :update?, policy_class: AdminProductCategoryPolicy
      ProductCategoryManagement.rename!(actor: Current.user, category:, name: category_params[:name], reason: category_params[:reason])
      redirect_to admin_product_categories_path, notice: t("admin_categories.updated")
    rescue ProductCategoryManagement::Invalid, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
      redirect_to admin_product_categories_path, alert: t("admin_categories.invalid")
    rescue ProductCategoryManagement::JournalFailure
      render plain: t("admin_categories.journal_unavailable"), status: :service_unavailable
    end

    private
      def category_params
        params.require(:product_category).permit(:name, :reason)
      end

      def no_store
        response.headers["Cache-Control"] = "private, no-store"
      end
  end
end
