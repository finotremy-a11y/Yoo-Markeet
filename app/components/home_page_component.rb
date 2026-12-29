class HomePageComponent < ViewComponent::Base
  def initialize(signed_in:, products:, shops:, product_images:, shop_logos:, shop_photos:, featured_shop:, favorite_product_ids:,
      can_add_to_cart:, orderable_product_ids:, product_prices:)
    @signed_in = signed_in
    @products = products
    @shops = shops
    @product_images = product_images
    @shop_logos = shop_logos
    @shop_photos = shop_photos
    @featured_shop = featured_shop
    @favorite_product_ids = favorite_product_ids
    @can_add_to_cart = can_add_to_cart
    @orderable_product_ids = orderable_product_ids
    @product_prices = product_prices
  end
end
