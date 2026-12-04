require "csv"
require "zip"

class SellerIndicatorExport
  class NoIndicators < StandardError; end
  class JournalFailure < StandardError; end

  def self.call(shop:, actor:)
    raise Pundit::NotAuthorizedError unless Rails.configuration.x.seller_indicator_export_enabled &&
      actor&.id && Current.session&.user_id == actor.id
    raise ActiveRecord::TransactionIsolationError if ApplicationRecord.connection.transaction_open?

    ApplicationRecord.uncached do
      ApplicationRecord.transaction(isolation: :read_committed) do
        actor.lock!("FOR NO KEY UPDATE")
        session = Session.lock.find_by(id: Current.session.id, user_id: actor.id)
        raise Pundit::NotAuthorizedError unless actor.active? && session&.resume!

        ShopSelection.verify_locked_context!(session)
        Current.session = session
        shop.lock!
        access = ShopAccess.resolve(user: actor)
        raise Pundit::NotAuthorizedError unless access&.shop&.id == shop.id

        Current.shop_access = access
        raise Pundit::NotAuthorizedError unless SellerIndicatorExportPolicy.new(actor, shop).create?

        ActsAsTenant.with_tenant(shop) do
          relations = indicator_relations(actor, shop, access)
          raise NoIndicators if relations.empty?

          snapshot = snapshot_for(relations)
          archive = render_archive(snapshot)
          raise Pundit::NotAuthorizedError unless session.resume!

          begin
            SellerIndicatorExportEvent.create!(shop:, actor:, kind: "indicators_csv_pdf")
          rescue ActiveRecord::ActiveRecordError => error
            raise JournalFailure, "Indicator export journal failed", cause: error
          end
          archive
        end
      end
    end
  end

  def self.indicator_relations(actor, shop, access)
    relations = {}
    if access.allows?(:orders)
      orders = SellerOrderPolicy::Scope.new(actor, Order.all).resolve.where(shop_id: shop.id)
      %w[submitted preparing ready].each { |status| relations[:"#{status}_orders"] = orders.where(status:) }
    end
    if shop.closed_at.nil? && access.allows?(:stock)
      products = ProductPolicy::Scope.new(actor, Product.all).resolve.where(shop_id: shop.id).select(:id)
      inventory = ProductInventory.where(shop_id: shop.id, product_id: products)
      available = "on_hand_quantity - reserved_quantity - allocated_quantity"
      relations[:out_of_stock] = inventory.where("#{available} = 0")
      relations[:low_stock] = inventory.where("#{available} > 0 AND low_stock_threshold IS NOT NULL AND #{available} <= low_stock_threshold")
    end
    if shop.closed_at.nil? && access.owner? && actor.seller?
      relations[:group_requests] = GroupRequestPolicy::Scope.new(actor, GroupRequest.all).resolve
        .where(shop_id: shop.id, status: "pending")
    end
    if shop.closed_at.nil? && access.allows?(:professional_customers)
      relations[:professional_customers] = ProfessionalCustomerPolicy::Scope.new(actor, ProfessionalCustomer.all).resolve
        .available.where(shop_id: shop.id)
    end
    if access.allows?(:invoice_drafts)
      relations[:preparing_drafts] = InvoiceDraftPolicy::Scope.new(actor, InvoiceDraft.all).resolve
        .where(shop_id: shop.id, status: "preparing")
    end
    if access.allows?(:messaging)
      relations[:unread_messages] = PersonalNotificationPolicy::Scope.new(actor, PersonalNotification.all).resolve
        .unread.where(kind: "message").joins(message_notification: { message: :conversation })
        .where(conversations: { shop_id: shop.id, scope_kind: "shop" })
    end
    relations
  end
  private_class_method :indicator_relations

  def self.snapshot_for(relations)
    query = Arel::SelectManager.new
    query.project(Arel::Nodes::NamedFunction.new("statement_timestamp", []).as("captured_at"))
    relations.each do |key, relation|
      count = relation.except(:order).select(Arel.star.count).arel.ast
      query.project(Arel::Nodes::Grouping.new(count).as(key.to_s))
    end
    row = ApplicationRecord.connection.select_one(query)
    timestamp = row.fetch("captured_at").in_time_zone("Europe/Paris").iso8601
    [ timestamp, relations.keys.map { |key| [ I18n.t("seller_indicator_export.labels.#{key}"), row.fetch(key.to_s).to_i ] } ]
  end
  private_class_method :snapshot_for

  def self.render_archive(snapshot)
    timestamp, rows = snapshot
    csv = CSV.generate(col_sep: ";", row_sep: "\n") do |file|
      file << [ I18n.t("seller_indicator_export.timestamp"), timestamp ]
      file << [ I18n.t("seller_indicator_export.indicator"), I18n.t("seller_indicator_export.value") ]
      rows.each { file << _1 }
    end
    pdf = Prawn::Document.new
    pdf.text I18n.t("seller_indicator_export.title"), size: 18
    pdf.move_down 12
    pdf.text "#{I18n.t('seller_indicator_export.timestamp')} : #{timestamp}"
    pdf.move_down 12
    rows.each { |label, value| pdf.text "#{label} : #{value}" }
    Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry("indicateurs.csv")
      zip.write(csv)
      zip.put_next_entry("indicateurs.pdf")
      zip.write(pdf.render)
    end.string
  end
  private_class_method :render_archive
end
