class HomeController < ApplicationController
  allow_unauthenticated_access
  skip_after_action :verify_authorized
  around_action :without_tenant

  def index
    @products = policy_scope(Product, policy_scope_class: PublicProductPolicy::Scope)
      .preload(:product_category).order("products.name", "products.id").limit(4).to_a
    @shops = policy_scope(Shop, policy_scope_class: PublicShopPolicy::Scope).order(:name, :id).limit(4).to_a
    if Current.user && policy(ProductFavorite.new(user: Current.user)).create?
      @favorite_product_ids = policy_scope(ProductFavorite).where(product_id: @products.map(&:id)).pluck(:product_id)
    end
    @can_add_to_cart = Current.user && policy(CartItem.new(cart: Cart.new(user: Current.user))).create?
    rules_by_product = ProductPriceRule.active.where(product_id: @products.map(&:id), customer_type: [ nil, "individual" ])
      .to_a.group_by(&:product_id)
    @product_prices = {}
    @orderable_product_ids = []
    @products.each do |product|
      rules = rules_by_product.fetch(product.id, [])
      next unless product.orderable_configuration?(active_price_rules: rules)

      @orderable_product_ids << product.id
      @product_prices[product.id] = product.price_for(customer_type: "individual", quantity: product.minimum_quantity,
        active_price_rules: rules)
    end
    media = policy_scope(ShopMedia, policy_scope_class: PublicShopMediaPolicy::Scope)
      .where(product_id: @products.map(&:id))
      .or(policy_scope(ShopMedia, policy_scope_class: PublicShopMediaPolicy::Scope)
        .where(product_id: nil, shop_id: @shops.map(&:id), kind: %w[logo shop_photo]))
      .order(:id)
    @product_images = {}
    @shop_logos = {}
    @shop_photos = {}
    media.each do |image|
      if image.product_id
        @product_images[image.product_id] ||= image
      elsif image.kind == "logo"
        @shop_logos[image.shop_id] ||= image
      else
        @shop_photos[image.shop_id] ||= image
      end
    end
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
