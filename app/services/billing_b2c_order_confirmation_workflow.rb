class BillingB2cOrderConfirmationWorkflow
  MARKER = "COMMANDE — TEST — NON VALABLE".freeze

  def self.capture!(order:, actor:, summary:)
    raise OrderSubmission::InvalidConfirmation unless BillingB2cCheckoutContext.available? &&
      Order.connection.transaction_open? && order.user_id == actor.id &&
      order.shop_id == ActsAsTenant.current_tenant&.id && order.summary == summary

    context = BillingB2cCheckoutContext.normalize!(summary.fetch("b2c_document_context"))
    snapshot = summary.slice("items", "subtotal_cents", "fee_cents", "total_cents", "b2c_document_context")
    snapshot["point"] = summary.fetch("point").slice("mode", "name", "location")
    snapshot["slot"] = summary.fetch("slot").slice("starts_at", "ends_at")
    raise OrderSubmission::InvalidConfirmation unless snapshot["b2c_document_context"] == context

    bytes = render(order:, snapshot:)
    BillingB2cOrderConfirmation.create!(shop_id: order.shop_id, order:, actor:, snapshot:, content: bytes,
      byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes), created_at: Time.current)
  end

  def self.render(order:, snapshot:)
    pdf = Prawn::Document.new(page_size: "A4", margin: [ 80, 40, 50, 40 ])
    pdf.font_families.update("Document" => {
      normal: Rails.root.join("vendor/fonts/DejaVuSans.ttf").to_s,
      bold: Rails.root.join("vendor/fonts/DejaVuSans-Bold.ttf").to_s
    })
    pdf.font("Document", size: 10)
    pdf.repeat(:all, dynamic: true) do
      pdf.bounding_box([ 0, pdf.bounds.top + 55 ], width: pdf.bounds.width, height: 45) do
        pdf.text MARKER, style: :bold
        pdf.text I18n.t("invoicing.b2c_confirmation_not_invoice")
      end
    end
    pdf.text I18n.t("invoicing.b2c_confirmation_title", number: order.id), style: :bold, size: 15
    pdf.text snapshot.fetch("point").fetch("name")
    pdf.text snapshot.fetch("point").fetch("location")
    pdf.text I18n.t("invoicing.b2c_confirmation_slot", starts_at: snapshot.fetch("slot").fetch("starts_at"),
      ends_at: snapshot.fetch("slot").fetch("ends_at"))
    pdf.move_down 10
    snapshot.fetch("items").each do |item|
      pdf.text I18n.t("invoicing.b2c_confirmation_item", name: item.fetch("name"), quantity: item.fetch("quantity"),
        amount: Money.new(item.fetch("line_total_cents"), "EUR").format)
    end
    pdf.move_down 10
    pdf.text I18n.t("invoicing.b2c_confirmation_subtotal", amount: Money.new(snapshot.fetch("subtotal_cents"), "EUR").format)
    pdf.text I18n.t("invoicing.b2c_confirmation_fee", amount: Money.new(snapshot.fetch("fee_cents"), "EUR").format)
    pdf.text I18n.t("invoicing.b2c_confirmation_total", amount: Money.new(snapshot.fetch("total_cents"), "EUR").format)
    pdf.render
  end
  private_class_method :render
end
