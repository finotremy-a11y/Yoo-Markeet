require "test_helper"
require "stringio"
require "timeout"

class ProductCategoryManagementConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @previous_setting = Rails.configuration.x.product_category_management_enabled
    Rails.configuration.x.product_category_management_enabled = true
    @admin = User.create!(email_address: "category-concurrency-admin@example.invalid", password: "password-long-enough", email_verified_at: Time.current)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @admin_session = @admin.sessions.create!(mfa_verified_at: Time.current)
    @owner = User.create!(email_address: "category-concurrency-owner@example.invalid", password: "password-long-enough", email_verified_at: Time.current, seller: true)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Ferme")
    @seller_session = @owner.sessions.create!
    @category = ProductCategory.create!(name: "Fruits concurrents")
    @product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Pomme", published: true) }
    Current.session = @admin_session
  end

  teardown do
    Current.reset
    ProductCategoryEvent.where(product_category_id: @category.id).delete_all
    ActsAsTenant.with_tenant(@shop) do
      ProductPriceRule.where(shop_id: @shop.id).delete_all
      Product.where(shop_id: @shop.id).delete_all
    end
    @category.delete
    Session.where(user_id: [ @owner.id, @admin.id ]).delete_all
    @shop.delete
    @application.delete
    @owner.destroy!
    @admin.destroy!
    Rails.configuration.x.product_category_management_enabled = @previous_setting
  end

  test "a selection waits for the audited archive then cannot assign the category" do
    worker = nil
    blocked = Queue.new
    ProductCategory.transaction do
      ProductCategoryManagement.archive!(actor: @admin, category: @category, reason: "Archivage")
      worker = seller_worker(blocked) do
        product = Product.find(@product.id)
        ProductCategorySelection.save!(product:, actor: @owner, category_id: @category.id)
      end
      wait_for_blocking(blocked)
    end
    assert_instance_of ActiveRecord::RecordInvalid, Timeout.timeout(30) { worker.value }
    assert_equal "archived", ProductCategoryEvent.find_by!(product_category: @category).action
    assert_nil ActsAsTenant.with_tenant(@shop) { @product.reload.product_category_id }
  ensure
    worker&.join(30)
  end

  test "an import waits for the audited archive then rolls back the full lot" do
    worker = nil
    blocked = Queue.new
    ProductCategory.transaction do
      ProductCategoryManagement.archive!(actor: @admin, category: @category, reason: "Archivage")
      worker = seller_worker(blocked) do
        csv = "name,unit,base_price,category,minimum_quantity,quantity_step\nPremier,kg,2.50,,1,1\nDeuxième,kg,3.00,Fruits concurrents,1,1\n"
        ProductCsvImporter.call(file: StringIO.new(csv), shop: @shop, actor: @owner)
      end
      wait_for_blocking(blocked)
    end
    assert_instance_of ProductCsvImporter::Invalid, Timeout.timeout(30) { worker.value }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal [ "Pomme" ], Product.pluck(:name)
      assert_empty ProductPriceRule.all
    end
    assert_equal "archived", ProductCategoryEvent.find_by!(product_category: @category).action
  ensure
    worker&.join(30)
  end

  test "concurrent changes serialize and record actual previous values" do
    worker = nil
    blocked = Queue.new
    ProductCategory.transaction do
      ProductCategoryManagement.rename!(actor: @admin, category: @category, name: "Premier nom", reason: "Premier")
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          Current.session = Session.find(@admin_session.id)
          category = ProductCategory.find(@category.id)
          blocked << connection.select_value("SELECT pg_backend_pid()")
          ProductCategoryManagement.rename!(actor: @admin, category:, name: "Deuxième nom", reason: "Deuxième")
        ensure
          Current.reset
        end
      end
      wait_for_blocking(blocked)
    end
    Timeout.timeout(30) { worker.value }
    assert_equal "Deuxième nom", @category.reload.name
    assert_equal [ [ "Fruits concurrents", "Premier nom" ], [ "Premier nom", "Deuxième nom" ] ],
      ProductCategoryEvent.where(product_category: @category).order(:id).pluck(:previous_name, :new_name)
  ensure
    worker&.join(30)
  end

  test "an administrator session revoked while a change waits on the actor lock is refused" do
    worker = nil
    blocked = Queue.new
    User.transaction do
      @admin.lock!
      @admin_session.destroy!
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          Current.session = Session.find(@admin_session.id)
          blocked << connection.select_value("SELECT pg_backend_pid()")
          begin
            ProductCategoryManagement.archive!(actor: @admin, category: ProductCategory.find(@category.id), reason: "Test")
          rescue Pundit::NotAuthorizedError => error
            error
          end
        ensure
          Current.reset
        end
      end
      wait_for_blocking(blocked)
    end
    assert_instance_of Pundit::NotAuthorizedError, Timeout.timeout(30) { worker.value }
    assert_nil @category.reload.archived_at
    assert_empty ProductCategoryEvent.where(product_category: @category)
  ensure
    worker&.join(30)
  end

  private
    def seller_worker(blocked, &operation)
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          Current.session = Session.find(@seller_session.id)
          ActsAsTenant.with_tenant(@shop) do
            blocked << connection.select_value("SELECT pg_backend_pid()")
            begin
              operation.call
            rescue ActiveRecord::RecordInvalid, ProductCsvImporter::Invalid => error
              error
            end
          end
        ensure
          Current.reset
        end
      end
    end

    def wait_for_blocking(queue)
      pid = Timeout.timeout(10) { queue.pop }
      sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
      ActiveRecord::Base.uncached do
        Timeout.timeout(10) { sleep 0.02 until ActiveRecord::Base.connection.select_value(sql).to_i.positive? }
      end
    end
end
