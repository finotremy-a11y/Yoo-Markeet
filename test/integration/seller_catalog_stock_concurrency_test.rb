require "test_helper"
require "timeout"
require "stringio"

# Bloc 13, increment 3: a revocation committed while a seller request or a stock alert waits on its lock
# is seen once the lock is granted.
class SellerCatalogStockConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    @previous_correction_setting = Rails.configuration.x.product_code_correction_enabled
    Rails.configuration.x.product_code_correction_enabled = true
    @owner = User.create!(email_address: "lock-owner@example.com", password: "password-long-enough", email_verified_at: Time.current)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @owner.update!(seller: true)
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme verrouillée")
    @staff = User.create!(email_address: "lock-staff@example.com", password: "password-long-enough", email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Farine", unit_code: "kg", minimum_quantity: 1, quantity_step: 1)
      @inventory = ProductInventory.create!(shop: @shop, product: @product, on_hand_quantity: 5, low_stock_threshold: 2)
      @membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      %w[catalog stock].each { @membership.permissions.create!(permission: _1, granted_by: @owner, granted_at: Time.current) }
    end
  end

  teardown do
    Rails.configuration.x.product_code_correction_enabled = @previous_correction_setting
    Current.reset
    users = [ @owner, @staff ]
    ActsAsTenant.without_tenant do
      events = ServiceNotificationEvent.where(product_inventory_id: @inventory.id)
      PersonalNotification.where(user_id: users.map(&:id)).delete_all
      events.delete_all
      StockMovement.where(shop_id: @shop.id).delete_all
      Product.transaction do
        [ ShopStaffEvent, ShopStaffPermission, ShopStaffInvitation, ShopStaffMembership, ProductImportPreview,
          ProductPriceRule, ProductInventory, ProductCodeCorrection, ProductCodeReservation, Product ].each { _1.where(shop_id: @shop.id).delete_all }
      end
    end
    Session.where(user_id: users.map(&:id)).delete_all
    @shop.delete
    @shop.seller_application.delete
    users.each(&:delete)
    @category&.delete
  end

  test "a stock movement waiting on the shop lock is refused once the revocation commits" do
    sign_in_as(@staff)
    get seller_product_inventory_path(@product)
    assert_response :success

    committed = holding(-> { @shop.lock! }) do
      Current.session = @owner.sessions.create!
      ShopStaffWorkflow.new(actor: @owner, shop: @shop).revoke!(@membership.id)
    end
    post seller_product_stock_movements_path(@product), params: { stock_movement: { movement_type: "receipt", quantity: "4", reason: "Pendant la révocation" } }

    assert committed.value
    assert_response :not_found
    assert_equal 5, ActsAsTenant.with_tenant(@shop) { @inventory.reload.on_hand_quantity }
  end

  test "a scheduled stock alert waiting on the membership lock is suppressed once the withdrawal commits" do
    ActsAsTenant.with_tenant(@shop) { @inventory.update!(on_hand_quantity: 1) }
    event = ServiceNotificationEvent.find_by!(product_inventory_id: @inventory.id, user_id: @staff.id)

    committed = holding(-> { ShopStaffMembership.lock.find(@membership.id) }) do
      @membership.permissions.where(permission: "stock").delete_all
    end
    assert_no_emails { StockLowNotificationJob.perform_now(@shop.id, @inventory.id, event.id) }

    assert committed.value
    assert_equal "suppressed", event.reload.email_status
  end

  test "a category selection waiting for archival is refused after the archive commits" do
    @category = ProductCategory.create!(name: "Épicerie")
    session = @staff.sessions.create!
    worker = nil
    backend_pid = Queue.new
    ProductCategory.transaction do
      @category.lock!
      @category.update!(archived_at: Time.current)
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          Current.session = Session.find(session.id)
          ActsAsTenant.with_tenant(@shop) do
            product = Product.find(@product.id)
            product.name = "Non enregistré"
            backend_pid << connection.select_value("SELECT pg_backend_pid()")
            begin
              ProductCategorySelection.save!(product:, actor: @staff, category_id: @category.id)
              :saved
            rescue ActiveRecord::RecordInvalid
              :denied
            end
          end
        ensure
          Current.reset
        end
      end
      pid = Timeout.timeout(10) { backend_pid.pop }
      sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
      ActiveRecord::Base.uncached do
        Timeout.timeout(10) do
          sleep 0.02 until ActiveRecord::Base.connection.select_value(sql).to_i.positive?
        end
      end
    end
    assert_equal :denied, Timeout.timeout(30) { worker.value }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "Farine", @product.reload.name
      assert_nil @product.product_category_id
    end
  ensure
    worker&.join(30)
  end

  test "an import waiting for category archival or renaming refuses the entire lot" do
    @category = ProductCategory.create!(name: "Épicerie")
    session = @staff.sessions.create!
    [ { archived_at: Time.current }, { archived_at: nil, name: "Nouveau nom" } ].each do |change|
      @category.update!(archived_at: nil, name: "Épicerie")
      worker = nil
      backend_pid = Queue.new
      ProductCategory.transaction do
        @category.lock!
        @category.update!(change)
        worker = import_worker(session, backend_pid)
        wait_for_blocking(backend_pid)
      end
      assert_equal "CSV row 3 is invalid", Timeout.timeout(30) { worker.value }
      ActsAsTenant.with_tenant(@shop) do
        assert_equal [ "Farine" ], Product.order(:name).pluck(:name)
        assert_empty ProductPriceRule.all
      end
    ensure
      worker&.join(30)
    end
  end

  test "an import waiting for catalog withdrawal creates no products or prices" do
    session = @staff.sessions.create!
    worker = nil
    backend_pid = Queue.new
    Shop.transaction do
      @shop.lock!
      ActsAsTenant.with_tenant(@shop) { @membership.permissions.where(permission: "catalog").delete_all }
      worker = import_worker(session, backend_pid, category: "")
      wait_for_blocking(backend_pid)
    end
    assert_equal :denied, Timeout.timeout(30) { worker.value }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal [ "Farine" ], Product.order(:name).pluck(:name)
      assert_empty ProductPriceRule.all
    end
  ensure
    worker&.join(30)
  end

  test "concurrent code assignments cannot overwrite the first assignment" do
    worker = nil
    backend_pid = Queue.new
    ActsAsTenant.with_tenant(@shop) do
      Product.transaction do
        @product.lock!
        @product.update!(code: "FIRST")
        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            ActsAsTenant.with_tenant(@shop) do
              stale = Product.find(@product.id)
              stale.code = "SECOND"
              backend_pid << connection.select_value("SELECT pg_backend_pid()")
              begin
                stale.save!
                :saved
              rescue ActiveRecord::RecordInvalid
                :immutable
              end
            end
          ensure
            Current.reset
          end
        end
        wait_for_blocking(backend_pid)
      end
      assert_equal :immutable, Timeout.timeout(30) { worker.value }
      assert_equal "FIRST", @product.reload.code
    end
  ensure
    worker&.join(30)
  end

  test "concurrent creation of the same shop code is decided by the unique index" do
    worker = nil
    backend_pid = Queue.new
    ActsAsTenant.with_tenant(@shop) do
      Product.transaction do
        @product.update!(code: "SAME")
        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            ActsAsTenant.with_tenant(@shop) do
              duplicate = Product.new(name: "Doublon", code: "SAME")
              backend_pid << connection.select_value("SELECT pg_backend_pid()")
              begin
                duplicate.save!(validate: false)
                :saved
              rescue ActiveRecord::RecordNotUnique
                :duplicate
              end
            end
          ensure
            Current.reset
          end
        end
        wait_for_blocking(backend_pid)
      end
      assert_equal :duplicate, Timeout.timeout(30) { worker.value }
      assert_equal 1, Product.where(code: "SAME").count
    end
  ensure
    worker&.join(30)
  end

  test "confirmation waiting for a product change rejects the entire preview" do
    previous_setting = Rails.configuration.x.product_import_preview_enabled
    Rails.configuration.x.product_import_preview_enabled = true
    @category = ProductCategory.create!(name: "Épicerie")
    session = @owner.sessions.create!
    Current.session = session
    preview = ActsAsTenant.with_tenant(@shop) do
      @product.update!(code: "A")
      ProductImportWorkflow.prepare!(file: preview_csv, shop: @shop, actor: @owner)
    end
    backend_pid = Queue.new
    worker = nil
    ActsAsTenant.with_tenant(@shop) do
      Product.transaction do
        @product.lock!
        @product.update!(name: "Modification concurrente")
        worker = confirmation_worker(session, preview[:token], backend_pid)
        wait_for_blocking(backend_pid)
      end
      assert_equal :changed, Timeout.timeout(30) { worker.value }
      assert_equal "Modification concurrente", @product.reload.name
      assert_not Product.exists?(code: "B")
      assert_empty ProductPriceRule.all
    end
  ensure
    worker&.join(30)
    Rails.configuration.x.product_import_preview_enabled = previous_setting
  end

  test "simultaneous confirmations serialize and produce one receipt and one set of prices" do
    previous_setting = Rails.configuration.x.product_import_preview_enabled
    Rails.configuration.x.product_import_preview_enabled = true
    @category = ProductCategory.create!(name: "Épicerie")
    session = @owner.sessions.create!
    Current.session = session
    preview = ActsAsTenant.with_tenant(@shop) do
      @product.update!(code: "A")
      ProductImportWorkflow.prepare!(file: preview_csv, shop: @shop, actor: @owner)
    end
    backend_pid = Queue.new
    workers = []
    Shop.transaction do
      @shop.lock!
      2.times { workers << confirmation_worker(session, preview[:token], backend_pid) }
      2.times { wait_for_blocking(backend_pid) }
    end
    assert_equal [ [ 1, 1 ], [ 1, 1 ] ], workers.map { |worker| Timeout.timeout(30) { worker.value } }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 2, Product.count
      assert_equal 2, ProductPriceRule.active.count
      assert_equal "confirmed", ProductImportPreview.sole.state
    end
  ensure
    workers&.each { _1.join(30) }
    Rails.configuration.x.product_import_preview_enabled = previous_setting
  end

  test "confirmation waiting for catalog permission withdrawal is denied without writes" do
    previous_setting = Rails.configuration.x.product_import_preview_enabled
    Rails.configuration.x.product_import_preview_enabled = true
    @category = ProductCategory.create!(name: "Épicerie")
    session = @staff.sessions.create!
    Current.session = session
    preview = ActsAsTenant.with_tenant(@shop) do
      @product.update!(code: "A")
      ProductImportWorkflow.prepare!(file: preview_csv, shop: @shop, actor: @staff)
    end
    backend_pid = Queue.new
    worker = nil
    Shop.transaction do
      @shop.lock!
      ActsAsTenant.with_tenant(@shop) { @membership.permissions.where(permission: "catalog").delete_all }
      worker = confirmation_worker(session, preview[:token], backend_pid, actor: @staff)
      wait_for_blocking(backend_pid)
    end
    assert_equal :denied, Timeout.timeout(30) { worker.value }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "Farine", @product.reload.name
      assert_not Product.exists?(code: "B")
      assert_empty ProductPriceRule.all
      assert_equal "pending", ProductImportPreview.sole.state
    end
  ensure
    worker&.join(30)
    Rails.configuration.x.product_import_preview_enabled = previous_setting
  end

  test "confirmation waiting for session revocation is denied without writes" do
    previous_setting = Rails.configuration.x.product_import_preview_enabled
    Rails.configuration.x.product_import_preview_enabled = true
    @category = ProductCategory.create!(name: "Épicerie")
    session = @owner.sessions.create!
    Current.session = session
    preview = ActsAsTenant.with_tenant(@shop) do
      @product.update!(code: "A")
      ProductImportWorkflow.prepare!(file: preview_csv, shop: @shop, actor: @owner)
    end
    backend_pid = Queue.new
    worker = nil
    User.transaction do
      @owner.lock!
      session.destroy!
      worker = confirmation_worker(session, preview[:token], backend_pid)
      wait_for_blocking(backend_pid)
    end
    assert_equal :denied, Timeout.timeout(30) { worker.value }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "Farine", @product.reload.name
      assert_not Product.exists?(code: "B")
      assert_empty ProductPriceRule.all
      assert_empty ProductImportPreview.all
    end
  ensure
    worker&.join(30)
    Rails.configuration.x.product_import_preview_enabled = previous_setting
  end

  test "confirmation waiting for category archival rejects the entire preview" do
    previous_setting = Rails.configuration.x.product_import_preview_enabled
    Rails.configuration.x.product_import_preview_enabled = true
    @category = ProductCategory.create!(name: "Épicerie")
    session = @owner.sessions.create!
    Current.session = session
    preview = ActsAsTenant.with_tenant(@shop) do
      @product.update!(code: "A")
      ProductImportWorkflow.prepare!(file: preview_csv, shop: @shop, actor: @owner)
    end
    backend_pid = Queue.new
    worker = nil
    ProductCategory.transaction do
      @category.lock!
      @category.update!(archived_at: Time.current)
      worker = confirmation_worker(session, preview[:token], backend_pid)
      wait_for_blocking(backend_pid)
    end
    assert_equal :changed, Timeout.timeout(30) { worker.value }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "Farine", @product.reload.name
      assert_not Product.exists?(code: "B")
      assert_empty ProductPriceRule.all
    end
  ensure
    worker&.join(30)
    Rails.configuration.x.product_import_preview_enabled = previous_setting
  end

  test "simultaneous code corrections cannot overwrite the winning correction" do
    session = @owner.sessions.create!
    Current.session = session
    tokens = ActsAsTenant.with_tenant(@shop) do
      @product.update!(code: "A")
      [ "B", "C" ].map { correction_preview(_1) }
    end
    backend_pid = Queue.new
    workers = []
    User.transaction do
      @owner.lock!
      2.times { |index| workers << correction_worker(session, tokens[index], backend_pid) }
      2.times { wait_for_blocking(backend_pid) }
    end
    assert_equal [ :changed, :corrected ], workers.map { |worker| Timeout.timeout(30) { worker.value } }.sort
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, ProductCodeCorrection.count
      assert_equal 2, ProductCodeReservation.count
      assert_includes %w[B C], @product.reload.code
    end
  ensure
    workers&.each { _1.join(30) }
  end

  test "a correction waiting on owner revocation is refused after the revocation commits" do
    session = @owner.sessions.create!
    Current.session = session
    token = ActsAsTenant.with_tenant(@shop) do
      @product.update!(code: "A")
      correction_preview("B")
    end
    backend_pid = Queue.new
    worker = nil
    User.transaction do
      @owner.lock!
      @owner.update!(seller: false)
      worker = correction_worker(session, token, backend_pid)
      wait_for_blocking(backend_pid)
    end
    assert_equal :denied, Timeout.timeout(30) { worker.value }
    assert_equal "A", @product.reload.code
  ensure
    worker&.join(30)
  end

  test "a correction refuses a code assigned by a concurrent committed product creation" do
    session = @owner.sessions.create!
    Current.session = session
    token = ActsAsTenant.with_tenant(@shop) do
      @product.update!(code: "A")
      correction_preview("B")
    end
    backend_pid = Queue.new
    worker = nil
    ActsAsTenant.with_tenant(@shop) do
      Product.transaction do
        Product.create!(name: "Attribution concurrente", code: "B")
        worker = correction_worker(session, token, backend_pid)
        wait_for_blocking(backend_pid)
      end
      assert_equal :reserved, Timeout.timeout(30) { worker.value }
      assert_equal "A", @product.reload.code
      assert_empty ProductCodeCorrection.all
    end
  ensure
    worker&.join(30)
  end

  test "import confirmation waiting on a correction cannot recreate its retired code" do
    previous_setting = Rails.configuration.x.product_import_preview_enabled
    Rails.configuration.x.product_import_preview_enabled = true
    @category = ProductCategory.create!(name: "Épicerie")
    session = @owner.sessions.create!
    Current.session = session
    preview, token = ActsAsTenant.with_tenant(@shop) do
      @product.update!(code: "A")
      [ ProductImportWorkflow.prepare!(file: preview_csv, shop: @shop, actor: @owner), correction_preview("C") ]
    end
    backend_pid = Queue.new
    worker = nil
    ActsAsTenant.with_tenant(@shop) do
      User.transaction do
        ProductCodeCorrectionWorkflow.confirm!(product_id: @product.id, token:, password: "password-long-enough", shop: @shop, actor: @owner)
        worker = confirmation_worker(session, preview.fetch(:token), backend_pid)
        wait_for_blocking(backend_pid)
      end
      assert_equal :unavailable, Timeout.timeout(30) { worker.value }
      assert_equal "C", @product.reload.code
      assert_not Product.exists?(code: "A")
      assert_not Product.exists?(code: "B")
      assert_empty ProductPriceRule.all
    end
  ensure
    worker&.join(30)
    Rails.configuration.x.product_import_preview_enabled = previous_setting
  end

  private
    def correction_preview(new_code)
      ProductCodeCorrectionWorkflow.preview!(product_id: @product.id, new_code:, reason: "Correction synthétique",
        shop: @shop, actor: @owner).fetch(:token)
    end

    def correction_worker(session, token, backend_pid)
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          Current.session = Session.find(session.id)
          ActsAsTenant.with_tenant(@shop) do
            backend_pid << connection.select_value("SELECT pg_backend_pid()")
            begin
              ProductCodeCorrectionWorkflow.confirm!(product_id: @product.id, token:, password: "password-long-enough", shop: @shop, actor: @owner)
              :corrected
            rescue ProductCodeCorrectionWorkflow::Invalid => error
              error.code
            rescue Pundit::NotAuthorizedError
              :denied
            end
          end
        ensure
          Current.reset
        end
      end
    end

    def preview_csv
      StringIO.new("code;name;description;category;base_price;unit;minimum_quantity;quantity_step\n" \
        "A;Premier;;Épicerie;2;kg;1;1\nB;Deuxième;;Épicerie;3;kg;1;1\n")
    end

    def confirmation_worker(session, token, backend_pid, actor: @owner)
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          Current.session = Session.find(session.id)
          ActsAsTenant.with_tenant(@shop) do
            backend_pid << connection.select_value("SELECT pg_backend_pid()")
            begin
              ProductImportWorkflow.confirm!(token: token, shop: @shop, actor: actor)
            rescue ProductImportWorkflow::Changed
              :changed
            rescue ProductImportWorkflow::Unavailable
              :unavailable
            rescue Pundit::NotAuthorizedError
              :denied
            end
          end
        ensure
          Current.reset
        end
      end
    end

    def import_worker(session, backend_pid, category: "Épicerie")
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          Current.session = Session.find(session.id)
          ActsAsTenant.with_tenant(@shop) do
            csv = "name,unit,base_price,category,minimum_quantity,quantity_step\nPremier,kg,2.50,,1,1\nDeuxième,kg,3.00,#{category},1,1\n"
            backend_pid << connection.select_value("SELECT pg_backend_pid()")
            begin
              ProductCsvImporter.call(file: StringIO.new(csv), shop: @shop, actor: @staff)
              :saved
            rescue ProductCsvImporter::Invalid => error
              error.message
            rescue Pundit::NotAuthorizedError
              :denied
            end
          end
        ensure
          Current.reset
        end
      end
    end

    def wait_for_blocking(backend_pid)
      pid = Timeout.timeout(10) { backend_pid.pop }
      sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
      ActiveRecord::Base.uncached do
        Timeout.timeout(10) { sleep 0.02 until ActiveRecord::Base.connection.select_value(sql).to_i.positive? }
      end
    end

    # Runs `change` in another connection while holding the lock taken by `lock`, and commits shortly
    # after the main thread has started to wait on that lock.
    def holding(lock, &change)
      locked = Queue.new
      thread = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ActsAsTenant.with_tenant(@shop) do
            ActiveRecord::Base.transaction do
              lock.call
              change.call
              locked << true
              sleep 0.5
            end
          end
          true
        ensure
          Current.reset
        end
      end
      Timeout.timeout(5) { locked.pop }
      thread
    end
end
