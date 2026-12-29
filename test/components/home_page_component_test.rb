require "test_helper"

class HomePageComponentTest < ViewComponent::TestCase
  include Rails.application.routes.url_helpers

  test "guests can access proximity search and sign in for groups" do
    render_inline(HomePageComponent.new(signed_in: false, products: [], shops: [], product_images: {}, shop_logos: {}, shop_photos: {}, featured_shop: nil, favorite_product_ids: nil, can_add_to_cart: false, orderable_product_ids: [], product_prices: {}))

    assert_selector "h1", text: "Le meilleur de nos fermes, près de chez vous."
    assert_selector "form[role=search][action='#{catalog_local_search_path}'] input[name=city][required]"
    assert_selector "section[aria-labelledby=home-nearby] [aria-hidden=true] svg"
    assert_selector "a[href='#{new_catalog_local_search_path}']", text: "Recherche avec GPS et options"
    assert_selector "a[href='#{new_session_path}']", text: "Accéder à mes groupes"
    assert_no_selector "a[href='#{catalog_favorites_path}']"
  end

  test "signed-in users have shortcuts to their existing groups and favorites" do
    render_inline(HomePageComponent.new(signed_in: true, products: [], shops: [], product_images: {}, shop_logos: {}, shop_photos: {}, featured_shop: nil, favorite_product_ids: [], can_add_to_cart: true, orderable_product_ids: [], product_prices: {}))

    assert_selector "h1", text: "Le meilleur de nos fermes, près de chez vous."
    assert_selector "a[href='#{groups_path}']", text: "Accéder à mes groupes"
    assert_selector "a[href='#{catalog_favorites_path}']", text: "Mes produits favoris"
    assert_selector "a[href='#{catalog_feed_index_path}']", text: "Publications des boutiques suivies"
  end
end
