require "test_helper"

# == Schema Information
#
# Table name: product_import_previews
#
#  id                 :bigint           not null, primary key
#  created_count      :integer
#  expires_at         :datetime         not null
#  page_count         :integer          not null
#  payload            :text
#  receipt_expires_at :datetime
#  state              :string           default("pending"), not null
#  token_digest       :string           not null
#  updated_count      :integer
#  visited_pages      :integer          default(0), not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  session_id         :bigint           not null
#  shop_id            :bigint           not null
#  user_id            :bigint           not null
#
# Indexes
#
#  index_product_import_previews_on_session_id       (session_id)
#  index_product_import_previews_on_shop_id          (shop_id)
#  index_product_import_previews_on_token_digest     (token_digest) UNIQUE
#  index_product_import_previews_on_user_id          (user_id)
#  index_product_import_previews_pending_expiration  (expires_at) WHERE ((state)::text = 'pending'::text)
#  index_product_import_previews_receipt_expiration  (receipt_expires_at) WHERE ((state)::text = 'confirmed'::text)
#
# Foreign Keys
#
#  fk_rails_...  (session_id => sessions.id) ON DELETE => cascade
#  fk_rails_...  (shop_id => shops.id)
#  fk_rails_...  (user_id => users.id)
#
class ProductImportPreviewTest < ActiveSupport::TestCase
  setup do
    @now = Time.zone.local(2026, 12, 3, 10)
    @user = users(:one)
    @other_user = users(:two)
    @shop = create_shop(@user, "Ferme synthétique")
    @other_shop = create_shop(@other_user, "Autre ferme synthétique")
    @session = @user.sessions.create!
    @other_session = @other_user.sessions.create!
  end

  test "payload is encrypted in the database and decrypts after reload" do
    ActsAsTenant.with_tenant(@shop) do
      payload = { rows: [ { code: "SYNTHETIC-001", name: "Produit synthétique" } ] }.to_json
      preview = create_preview(payload:)
      stored = ProductImportPreview.connection.select_value(
        ProductImportPreview.where(id: preview.id).select(:payload).to_sql
      )

      assert_not_equal payload, stored
      assert_not_includes stored, "SYNTHETIC-001"
      assert_not_includes stored, "Produit synthétique"
      assert JSON.parse(stored).key?("p")
      assert_equal payload, preview.reload.payload
    end
  end

  test "pending and confirmed states require consistent payload and receipt fields" do
    ActsAsTenant.with_tenant(@shop) do
      preview = create_preview
      [
        { payload: nil }, { receipt_expires_at: @now }, { created_count: 0 },
        { updated_count: 0 }, { visited_pages: -1 }, { page_count: 0 },
        { state: "unknown" }, { expires_at: nil }
      ].each do |attributes|
        preview.reload.assign_attributes(attributes)
        assert_not preview.valid?, attributes.inspect
      end

      preview.reload.update!(confirmed_attributes)
      assert preview.reload.confirmed?
      assert_nil preview.payload
      assert_nil ProductImportPreview.connection.select_value(
        ProductImportPreview.where(id: preview.id).select(:payload).to_sql
      )
      [
        { payload: "{}" }, { receipt_expires_at: nil }, { created_count: nil },
        { updated_count: nil }, { created_count: -1 }, { updated_count: -1 }
      ].each do |attributes|
        preview.reload.assign_attributes(attributes)
        assert_not preview.valid?, attributes.inspect
      end
    end
  end

  test "database enforces state coherence pages token uniqueness and foreign keys" do
    ActsAsTenant.with_tenant(@shop) do
      preview = create_preview
      [
        { state: "unknown" }, { payload: nil }, { receipt_expires_at: @now },
        { created_count: 0 }, { updated_count: 0 }, { page_count: 0 },
        { visited_pages: -1 }, { token_digest: "" }, { token_digest: nil },
        { expires_at: nil }, { state: "confirmed", payload: nil },
        confirmed_attributes.merge(payload: "{}"),
        confirmed_attributes.merge(created_count: nil),
        confirmed_attributes.merge(updated_count: -1)
      ].each do |attributes|
        assert_db_refuses(ActiveRecord::StatementInvalid) { preview.update_columns(attributes) }
      end
      preview.reload
      assert_db_refuses(ActiveRecord::RecordNotUnique) do
        preview.dup.save!(validate: false)
      end
      %i[shop_id user_id session_id].each do |attribute|
        assert_db_refuses(ActiveRecord::InvalidForeignKey) { preview.update_columns(attribute => -1) }
        assert_db_refuses(ActiveRecord::NotNullViolation) { preview.update_columns(attribute => nil) }
      end
    end
  end

  test "tenant scoping hides other shops and a session must belong to its user" do
    preview = ActsAsTenant.with_tenant(@shop) { create_preview }
    ActsAsTenant.with_tenant(@other_shop) do
      other = create_preview(user: @other_user, session: @other_session)
      assert_not ProductImportPreview.exists?(preview.id)
      assert_equal [ other.id ], ProductImportPreview.pluck(:id)
      assert_not other.update(session: @session)
      assert other.errors.of_kind?(:session, :invalid)
    end
  end

  test "expiration uses the state deadline inclusively" do
    ActsAsTenant.with_tenant(@shop) do
      pending = create_preview(expires_at: @now)
      confirmed = create_preview(**confirmed_attributes, expires_at: @now - 1.day)
      assert pending.expired?(at: @now)
      assert_not pending.expired?(at: @now - 1.second)
      assert_not confirmed.expired?(at: @now)
      assert confirmed.expired?(at: @now + 1.hour)
      assert_equal [ pending.id ], ProductImportPreview.expired(@now).pluck(:id)
    end
  end

  test "session destroy and bulk deletion cascade to pending previews and confirmed receipts" do
    %i[destroy delete_all].each do |deletion|
      session = @user.sessions.create!
      ids = ActsAsTenant.with_tenant(@shop) do
        [ create_preview(session:), create_preview(session:, **confirmed_attributes) ].map(&:id)
      end

      if deletion == :destroy
        session.destroy!
      else
        Session.where(id: session.id).delete_all
      end

      ActsAsTenant.without_tenant { assert_empty ProductImportPreview.where(id: ids) }
    end
  end

  test "cleanup crosses tenants deletes only expired previews and never changes categories or their journal" do
    category = ProductCategory.create!(name: "Catégorie synthétique")
    event = ProductCategoryEvent.create!(product_category: category, actor: @user,
      action: "created", reason: "Test synthétique", new_name: category.name, created_at: @now - 10.years)
    category_before = category.attributes
    event_before = event.attributes
    expired_ids = []
    kept_ids = []

    [ [ @shop, @user, @session ], [ @other_shop, @other_user, @other_session ] ].each do |shop, user, session|
      ActsAsTenant.with_tenant(shop) do
        expired_ids << create_preview(user:, session:, expires_at: @now).id
        expired_ids << create_preview(user:, session:, **confirmed_attributes,
          expires_at: @now + 1.day, receipt_expires_at: @now).id
        kept_ids << create_preview(user:, session:, expires_at: @now + 1.second).id
        kept_ids << create_preview(user:, session:, **confirmed_attributes, expires_at: @now - 1.day).id
      end
    end

    ActsAsTenant.with_tenant(@shop) do
      assert_equal 4, ProductImportPreviewCleanupJob.perform_now(at: @now)
      assert_equal @shop, ActsAsTenant.current_tenant
      assert_equal 0, ProductImportPreviewCleanupJob.perform_now(at: @now)
    end

    ActsAsTenant.without_tenant do
      assert_empty ProductImportPreview.where(id: expired_ids)
      assert_equal kept_ids.sort, ProductImportPreview.where(id: kept_ids).order(:id).pluck(:id)
    end
    assert_equal category_before, category.reload.attributes
    assert_equal event_before, event.reload.attributes
  end

  test "cleanup reports failures rethrows and restores the tenant" do
    ActsAsTenant.with_tenant(@shop) { create_preview(expires_at: @now) }
    error = StandardError.new("Synthetic cleanup failure")
    reports = []
    reporter = Object.new
    reporter.define_singleton_method(:report) do |exception, **options|
      reports << [ exception, options ]
    end
    Rails.error.subscribe(reporter)
    subscriber = ->(_name, _start, _finish, _id, payload) {
      raise error if payload[:sql].match?(/\A\s*DELETE FROM "product_import_previews"/)
    }

    ActsAsTenant.with_tenant(@shop) do
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        assert_same error, assert_raises(StandardError) {
          ProductImportPreviewCleanupJob.new.perform(at: @now)
        }
      end
      assert_equal @shop, ActsAsTenant.current_tenant
    end
    assert_equal 1, reports.size
    assert_same error, reports.sole.first
    assert_equal false, reports.sole.last.fetch(:handled)
    assert_equal "ProductImportPreviewCleanupJob", reports.sole.last.fetch(:context).fetch(:job)
  ensure
    Rails.error.unsubscribe(reporter) if reporter
  end

  test "restoration cleanup discards even unexpired restored previews and receipts while disabled" do
    category = ProductCategory.create!(name: "Catégorie après restauration")
    pending = ActsAsTenant.with_tenant(@shop) { create_preview(expires_at: @now + 1.day) }
    receipt = ActsAsTenant.with_tenant(@other_shop) do
      create_preview(user: @other_user, session: @other_session, **confirmed_attributes)
    end
    previous_setting = Rails.configuration.x.product_import_preview_enabled
    Rails.configuration.x.product_import_preview_enabled = true
    assert_raises(RuntimeError) { ProductImportPreviewCleanupJob.discard_after_restore! }
    Rails.configuration.x.product_import_preview_enabled = false
    assert_equal 2, ProductImportPreviewCleanupJob.discard_after_restore!
    ActsAsTenant.without_tenant { assert_empty ProductImportPreview.where(id: [ pending.id, receipt.id ]) }
    assert ProductCategory.exists?(category.id)
  ensure
    Rails.configuration.x.product_import_preview_enabled = previous_setting
  end

  private
    def create_shop(owner, name)
      application = SellerApplication.create!(user: owner, status: "accepted")
      owner.update!(seller: true)
      Shop.create!(user: owner, seller_application: application, name:)
    end

    def create_preview(**attributes)
      ProductImportPreview.create!({
        user: @user, session: @session, token_digest: Digest::SHA256.hexdigest(SecureRandom.hex(32)),
        payload: { rows: [ { code: "SYNTHETIC-001" } ] }.to_json, page_count: 2,
        expires_at: @now + 30.minutes
      }.merge(attributes))
    end

    def confirmed_attributes
      { state: "confirmed", payload: nil, receipt_expires_at: @now + 1.hour, created_count: 1, updated_count: 0 }
    end

    def assert_db_refuses(error_class, &block)
      assert_raises(error_class) { ActiveRecord::Base.transaction(requires_new: true, &block) }
    end
end
