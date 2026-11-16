module Catalog
  class CategoriesController < ApplicationController
    allow_unauthenticated_access
    around_action :without_tenant

    def index
      categories = policy_scope(Product, policy_scope_class: PublicProductPolicy::Scope)
        .where.not(category: [ nil, "" ]).select(:category).distinct.order(:category)
      @pagy, @categories = pagy(:offset, categories)
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end
