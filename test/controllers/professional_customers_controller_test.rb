require "test_helper"
require_relative "../test_helpers/professional_scenario_helper"

class ProfessionalCustomersControllerTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper

  setup do
    @previous_flag = Rails.configuration.x.order_checkout_enabled
    Rails.configuration.x.order_checkout_enabled = true
    build_professional_scenario
    Current.reset
  end

  teardown do
    Rails.configuration.x.order_checkout_enabled = @previous_flag
    Current.reset
  end

  test "seller manages tenant-scoped contacts addresses and audited explicit independent permissions" do
    sign_in_as(@seller)
    get seller_professional_customers_path
    assert_response :success
    get seller_professional_customer_path(@customer)
    assert_response :success
    assert_includes response.body, I18n.t("professionals.contact_not_access")
    get edit_seller_professional_customer_path(@customer)
    assert_response :success
    get new_seller_professional_customer_path
    assert_response :success
    post seller_professional_customer_professional_addresses_path(@customer),
      params: { professional_address: { purpose: "delivery", address: "Cantine", instructions: "Accueil" } }
    assert_redirected_to seller_professional_customer_path(@customer)
    post seller_professional_customer_professional_customer_accesses_path(@customer),
      params: { professional_customer_access: { account_email: @buyer.email_address, can_order: "0", can_view_deliveries: "1", can_view_invoice_drafts: "0" } }
    assert_redirected_to seller_professional_customer_path(@customer)
    ActsAsTenant.with_tenant(@shop) do
      @access.reload
      assert_not @access.allows?(:can_order)
      assert @access.allows?(:can_view_deliveries)
      assert_not @access.allows?(:can_view_invoice_drafts)
      event = @customer.professional_customer_events.order(:id).last
      assert_equal @seller.id, event.actor_id
      assert_equal "ProfessionalCustomerAccess", event.record_type
      assert_includes event.changed_fields, "can_order"
      assert_not_includes event.changed_fields.to_json, @buyer.email_address
    end
    patch seller_professional_customer_professional_customer_access_path(@customer, @access)
    assert_redirected_to seller_professional_customer_path(@customer)
    ActsAsTenant.with_tenant(@shop) { assert_not @access.reload.allows?(:can_view_deliveries) }
  end

  test "another shop and a contact without seller status cannot read or modify the customer" do
    sign_in_as(@buyer)
    get seller_professional_customer_path(@customer)
    assert_response :not_found
    post seller_professional_customer_professional_contacts_path(@customer),
      params: { professional_contact: { name: "Intruder", email_address: "intruder@example.com", functions: %w[delivery] } }
    assert_response :not_found
    @buyer.update!(seller: true)
    application = SellerApplication.create!(user: @buyer, status: "accepted")
    Shop.create!(user: @buyer, seller_application: application, name: "Another shop")
    get seller_professional_customer_path(@customer)
    assert_response :not_found
    patch seller_professional_customer_professional_customer_access_path(@customer, @access)
    assert_response :not_found
    get seller_professional_customers_path
    assert_response :success
    assert_not_includes response.body, @customer.name
  end

  test "only an explicit ordering permission permits selecting professional checkout" do
    sign_in_as(@buyer)
    get edit_cart_professional_context_path(@cart)
    assert_response :success
    patch cart_professional_context_path(@cart), params: { professional_context: {
      professional_customer_id: @customer.id, ordering_contact_id: @contact.id, delivery_contact_id: @contact.id
    } }
    assert_redirected_to edit_cart_professional_context_path(@cart)
    get edit_cart_professional_context_path(@cart)
    assert_response :success
    assert_includes response.body, @contact.name
    ActsAsTenant.with_tenant(@shop) { @access.update!(can_order: false, can_view_invoice_drafts: true) }
    patch cart_professional_context_path(@cart), params: { professional_context: { professional_customer_id: @customer.id } }
    assert_redirected_to edit_cart_professional_context_path(@cart)
    follow_redirect!
    assert_includes response.body, I18n.t("professionals.invalid_context")
    Rails.configuration.x.order_checkout_enabled = false
    get edit_cart_professional_context_path(@cart)
    assert_response :not_found
  end

  test "cart price follows professional ordering permission and disappears after revocation" do
    ActsAsTenant.with_tenant(@shop) do
      Current.session = @seller.sessions.create!
      ProductPricing.replace_rules!(product: @product, actor: @seller,
        values: { "base" => "2.00", "professional" => "1.50" })
      @cart.update!(professional_customer: @customer)
    end
    sign_in_as(@buyer)
    get cart_path(@cart)
    assert_response :success
    assert_includes response.body, Money.new(150, "EUR").format
    ActsAsTenant.with_tenant(@shop) { @access.update!(can_order: false) }
    get cart_path(@cart)
    assert_response :success
    assert_includes response.body, I18n.t("cart.line_status.context_unavailable")
    assert_not_includes response.body, Money.new(150, "EUR").format
  end

  test "contact email does not enrol an account and an unverified account cannot be habilitated" do
    unverified = User.create!(email_address: "unverified-professional@example.com", password: "password")
    sign_in_as(@seller)
    post seller_professional_customer_professional_contacts_path(@customer),
      params: { professional_contact: { name: "Facturation", email_address: unverified.email_address, functions: %w[billing accounting] } }
    assert_redirected_to seller_professional_customer_path(@customer)
    post seller_professional_customer_professional_customer_accesses_path(@customer),
      params: { professional_customer_access: { account_email: unverified.email_address, can_order: "1", can_view_invoice_drafts: "1" } }
    assert_redirected_to seller_professional_customer_path(@customer)
    follow_redirect!
    assert_includes response.body, I18n.t("professionals.verified_account_required")
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 2, @customer.professional_contacts.count
      assert_not @customer.professional_customer_accesses.exists?(user_id: unverified.id)
    end
  end

  test "a professional customer collaborator manages contacts without gaining orders or invoices" do
    staff = User.create!(email_address: "professional-staff@example.com", password: "password", email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      membership.permissions.create!(permission: "professional_customers", granted_by: @seller, granted_at: Time.current)
      membership
    end
    sign_in_as(staff)
    get seller_professional_customer_path(@customer)
    assert_response :success
    assert_select "a[href=?]", new_seller_professional_customer_invoice_draft_path(@customer), count: 0
    assert_select "h2", text: I18n.t("invoicing.list"), count: 0
    assert_select "h2", text: I18n.t("orders.received"), count: 0

    post seller_professional_customer_professional_contacts_path(@customer), params: {
      professional_contact: { name: "Livraisons", email_address: "delivery@example.com", functions: %w[delivery] }
    }
    assert_redirected_to seller_professional_customer_path(@customer)
    ActsAsTenant.with_tenant(@shop) do
      contact = @customer.professional_contacts.find_by!(name: "Livraisons")
      assert_equal staff.id, @customer.professional_customer_events.find_by!(record_type: "ProfessionalContact", record_id: contact.id).actor_id
    end
    get new_seller_professional_customer_invoice_draft_path(@customer)
    assert_response :not_found

    Current.session = @seller_session
    ShopStaffWorkflow.new(actor: @seller, shop: @shop).revoke!(membership.id)
    Current.reset
    post seller_professional_customer_professional_contacts_path(@customer), params: {
      professional_contact: { name: "Révoqué", email_address: "revoked@example.com", functions: %w[delivery] }
    }
    assert_redirected_to shop_selection_path
    assert_not ActsAsTenant.with_tenant(@shop) { @customer.professional_contacts.exists?(name: "Révoqué") }
  end

  test "an unrelated permission cannot access professional customer records" do
    staff = User.create!(email_address: "other-professional-staff@example.com", password: "password", email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      membership.permissions.create!(permission: "catalog", granted_by: @seller, granted_at: Time.current)
    end
    sign_in_as(staff)
    get seller_professional_customers_path
    assert_response :not_found
    get seller_professional_customer_path(@customer)
    assert_response :not_found
    post seller_professional_customer_professional_contacts_path(@customer), params: {
      professional_contact: { name: "Interdit", email_address: "forbidden@example.com", functions: %w[delivery] }
    }
    assert_response :not_found
    assert_not ActsAsTenant.with_tenant(@shop) { @customer.professional_contacts.exists?(name: "Interdit") }
  end

  test "withdrawing professional access after opening a customer blocks changes to its records" do
    staff = User.create!(email_address: "withdrawn-professional@example.com", password: "password", email_verified_at: Time.current)
    membership, address = ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers catalog].each do |permission|
        membership.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
      address = @customer.professional_addresses.create!(shop: @shop, purpose: "delivery", address: "Ferme")
      [ membership, address ]
    end
    sign_in_as(staff)
    get seller_professional_customer_path(@customer)
    assert_response :success
    Current.session = @seller_session
    ShopStaffWorkflow.new(actor: @seller, shop: @shop).update_permissions!(membership.id, %w[catalog])
    Current.reset

    before = ActsAsTenant.with_tenant(@shop) do
      [ @contact.reload.attributes, address.reload.attributes, @access.reload.attributes,
        @customer.professional_customer_events.count, @customer.professional_contacts.count ]
    end
    patch seller_professional_customer_professional_contact_path(@customer, @contact)
    assert_response :not_found
    patch seller_professional_customer_professional_address_path(@customer, address)
    assert_response :not_found
    patch seller_professional_customer_professional_customer_access_path(@customer, @access)
    assert_response :not_found
    post seller_professional_customer_professional_contacts_path(@customer), params: {
      professional_contact: { name: "Refusé", email_address: "refused@example.com", functions: %w[delivery] }
    }
    assert_response :not_found
    ActsAsTenant.with_tenant(@shop) do
      assert_equal before, [ @contact.reload.attributes, address.reload.attributes, @access.reload.attributes,
        @customer.professional_customer_events.count, @customer.professional_contacts.count ]
    end
  end

  test "nested professional records cannot be changed through another customer" do
    other, address = ActsAsTenant.with_tenant(@shop) do
      [ ProfessionalCustomer.create!(name: "Autre client"),
        @customer.professional_addresses.create!(shop: @shop, purpose: "delivery", address: "Ferme") ]
    end
    sign_in_as(@seller)
    before = ActsAsTenant.with_tenant(@shop) do
      [ @contact.reload.attributes, address.reload.attributes, @access.reload.attributes, ProfessionalCustomerEvent.count ]
    end
    patch seller_professional_customer_professional_contact_path(other, @contact)
    assert_response :not_found
    patch seller_professional_customer_professional_address_path(other, address)
    assert_response :not_found
    patch seller_professional_customer_professional_customer_access_path(other, @access)
    assert_response :not_found
    ActsAsTenant.with_tenant(@shop) do
      assert_equal before, [ @contact.reload.attributes, address.reload.attributes, @access.reload.attributes, ProfessionalCustomerEvent.count ]
    end
  end

  test "delivery note permission neither grants ordering nor exposes another contact's documents" do
    order = note = nil
    ActsAsTenant.with_tenant(@shop) do
      order = submit_professional_order
      deliver_professional_order(order)
      note = order.reload.delivery_note
    end
    sign_in_as(@buyer)
    get delivery_note_path(note)
    assert_response :not_found
    ActsAsTenant.with_tenant(@shop) { @access.update!(can_order: false, can_view_deliveries: true) }
    get delivery_note_path(note)
    assert_response :success
    assert_includes response.body, "BROUILLON — NON ÉMIS"
    assert_includes response.body, "Destinataire initial"
    assert_includes response.body, Money.new(352, "EUR").format
    assert_equal "no-store", response.headers["Cache-Control"]
    unrelated = User.create!(email_address: "other-contact@example.com", password: "password", email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      @customer.professional_customer_accesses.create!(shop: @shop, user: unrelated, can_order: true, can_view_deliveries: true, can_view_invoice_drafts: true)
    end
    sign_in_as(unrelated)
    get delivery_note_path(note)
    assert_response :not_found
    get order_path(order)
    assert_response :not_found
    sign_in_as(@seller)
    get delivery_note_path(note)
    assert_response :success
    ActsAsTenant.with_tenant(@shop) { @access.update!(revoked_at: Time.current) }
    sign_in_as(@buyer)
    get delivery_note_path(note)
    assert_response :not_found
    get order_path(order)
    assert_response :success
  end
end
