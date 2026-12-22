module BillingIssuerAssignmentStub
  def create_other_billing_issuer!
    seller = User.create!(email_address: "issuer-#{SecureRandom.uuid}@example.test",
      password: "synthetic-password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Synthetic other shop")
    ActsAsTenant.with_tenant(shop) do
      BillingIssuer.create!(shop:, legal_reference: "SYNTHETIC-#{SecureRandom.uuid}",
        legal_identity: { "name" => "Synthetic issuer", "address" => "Synthetic address" })
    end
  end

  def with_issuer_assignment(shop:, issuer:)
    assignment = Struct.new(:billing_issuer_id).new(issuer.id)
    scope = Object.new
    scope.define_singleton_method(:find_by!) do |shop_id:|
      raise "Unexpected shop in issuer lookup" unless shop_id == shop.id

      assignment
    end
    original_lock = BillingIssuerShop.method(:lock)
    BillingIssuerShop.define_singleton_method(:lock) { scope }
    yield
  ensure
    BillingIssuerShop.define_singleton_method(:lock, original_lock) if original_lock
  end
end
