require "test_helper"

class Catalog::LocalSearchesControllerTest < ActionDispatch::IntegrationTest
  setup do
    Municipality.create!(code: "81004", name: "Albi", postal_codes: [ "81000" ], latitude: 43.925, longitude: 2.148)
    Municipality.create!(code: "75056", name: "Paris", postal_codes: [ "75001" ], latitude: 48.856, longitude: 2.352)
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    @shop = Shop.create!(user: seller, seller_application: application, name: "Ferme d'Albi", city: "Albi", postal_code: "81000")
    ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Pomme", published: true) }
  end

  test "manual commune search requires no GPS and uses the selected radius" do
    get new_catalog_local_search_path
    assert_response :success
    post catalog_local_search_path, params: { mode: "manual", city: "Albi", postal_code: "81000", radius: 5 }
    assert_response :success
    assert_select "h3", text: "Ferme d'Albi"
    post catalog_local_search_path, params: { mode: "manual", city: "Paris", postal_code: "75001", radius: 5 }
    assert_response :success
    assert_select "h3", count: 0
    post catalog_local_search_path, params: { mode: "manual", city: "Inconnue", radius: 5 }
    assert_response :unprocessable_entity
  end

  test "GPS coordinates are not stored, echoed, or included in application parameter logs" do
    before = Shop.find(@shop.id).attributes
    post catalog_local_search_path, params: { mode: "gps", latitude: "43.9251234", longitude: "2.1481234", radius: 5 }
    assert_response :success
    assert_select "h3", text: "Ferme d'Albi"
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_no_match "43.9251234", response.body
    assert_no_match "2.1481234", response.body
    assert_equal before, @shop.reload.attributes
    filtered = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      .filter("latitude" => "43.9251234", "longitude" => "2.1481234")
    assert_equal "[FILTERED]", filtered["latitude"]
    assert_equal "[FILTERED]", filtered["longitude"]
  end

  test "invalid GPS coordinates and radius are rejected" do
    post catalog_local_search_path, params: { mode: "gps", latitude: 91, longitude: 0, radius: 5 }
    assert_response :unprocessable_entity
    post catalog_local_search_path, params: { mode: "gps", latitude: 0, longitude: 0, radius: 0 }
    assert_response :unprocessable_entity
    post catalog_local_search_path, params: { mode: "gps", latitude: [ "43.9" ], longitude: "2.1", radius: 5 }
    assert_response :unprocessable_entity
    post catalog_local_search_path, params: { mode: "gps", latitude: "43.9", longitude: "2.1", radius: [ "5" ] }
    assert_response :unprocessable_entity
  end

  test "GPS coordinates do not appear in active record logs" do
    output = StringIO.new
    previous_logger = ActiveRecord::Base.logger
    ActiveRecord::Base.logger = ActiveSupport::Logger.new(output, level: :debug)
    post catalog_local_search_path, params: { mode: "gps", latitude: "43.9251234", longitude: "2.1481234", radius: 5 }
    assert_response :success
    assert_no_match "43.9251234", output.string
    assert_no_match "2.1481234", output.string
  ensure
    ActiveRecord::Base.logger = previous_logger
  end

  test "proximity results are paginated without echoing GPS coordinates" do
    20.times do |index|
      seller = User.create!(email_address: "farm#{index}@example.com", password_digest: users(:one).password_digest,
        email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: seller, status: "accepted")
      shop = Shop.create!(user: seller, seller_application: application, name: "Ferme #{index}", city: "Albi", postal_code: "81000")
      ActsAsTenant.with_tenant(shop) { Product.create!(name: "Pomme", published: true) }
    end
    params = { mode: "gps", latitude: "43.9251234", longitude: "2.1481234", radius: 5 }
    post catalog_local_search_path, params: params
    assert_response :success
    assert_select "article", count: 20
    assert_no_match "43.9251234", response.body
    post catalog_local_search_path, params: params.merge(page: 2)
    assert_response :success
    assert_select "article", count: 1
    assert_no_match "2.1481234", response.body
  end
end
