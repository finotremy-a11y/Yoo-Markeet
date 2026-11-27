module Catalog
  class CategoriesController < ApplicationController
    allow_unauthenticated_access
    around_action :without_tenant

    def index
      categories = policy_scope(Product, policy_scope_class: PublicProductPolicy::Scope)
        .left_joins(:product_category)
        .where("products.product_category_id IS NOT NULL OR (products.category IS NOT NULL AND products.category <> '')")
        .select("products.product_category_id, COALESCE(product_categories.name, products.category) AS category")
        .distinct.order(Arel.sql("category ASC, products.product_category_id ASC"))
      @pagy, @categories = pagy(:offset, categories)
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end
