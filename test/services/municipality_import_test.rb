require "test_helper"
require "tempfile"

class MunicipalityImportTest < ActiveSupport::TestCase
  test "import is repeatable and locates existing shops from official coordinates" do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme", city: "Albi", postal_code: "81000")
    assert_nil shop.municipality_id
    data = [
      { code: "81004", nom: "Albi", codesPostaux: [ "81000" ], centre: { coordinates: [ 2.148, 43.925 ] } },
      { code: "99999", nom: "Sans centre", codesPostaux: [], centre: nil }
    ]
    Tempfile.create([ "communes", ".json" ]) do |file|
      file.write(data.to_json)
      file.flush
      assert_equal({ imported: 1, skipped_without_coordinates: 1 }, MunicipalityImport.call(path: file.path))
      assert_equal({ imported: 1, skipped_without_coordinates: 1 }, MunicipalityImport.call(path: file.path))
    end
    assert_equal "81004", shop.reload.municipality.code
    assert_equal 1, Municipality.count
  end
end
