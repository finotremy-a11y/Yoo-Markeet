require "digest"
require "stringio"
require Rails.root.join("lib/billing_b2b_delivery_quantities")
require Rails.root.join("lib/billing_b2b_delivery_time")
require Rails.root.join("lib/billing_b2b_delivery_proof_history")
require Rails.root.join("lib/billing_b2b_delivery_customer")

# Synthetic laboratory only. A visual attestation is not a cryptographic signature.
class BillingB2bDeliveryProofWorkflow
  class Ineligible < StandardError
    attr_reader :note_id, :code

    def initialize(message = "B2B delivery proof unavailable", note_id: nil, code: :unavailable)
      @note_id = note_id
      @code = code
      super(message)
    end
  end
  class Invalid < StandardError; end
  class Conflict < Invalid; end

  Review = Data.define(:view_event_id, :bytes)
  UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
  MARKER = "DOCUMENT SYNTHETIQUE TEST - SANS VALEUR".freeze
  SIGNATURE = "SIGNATURE FICTIVE TEST".freeze
  RECEIVER = "RECEPTIONNAIRE FICTIF TEST".freeze
  LOCATION = "LIEU FICTIF TEST".freeze
  RESERVATIONS = "AUCUNE RESERVE - TEST".freeze
  CONTEST_REASONS = BillingB2bDeliveryProofHistory::CONTEST_REASONS
  MAX_BYTES = 2.megabytes
  MAX_ITEMS = 200
  WRITE_TOKEN = Object.new.freeze
  WRITE_CONTEXT = :billing_b2b_delivery_proof_write
  private_constant :UUID, :MARKER, :SIGNATURE, :RECEIVER, :LOCATION, :RESERVATIONS, :CONTEST_REASONS,
    :MAX_BYTES, :MAX_ITEMS, :WRITE_TOKEN, :WRITE_CONTEXT

  # This is an opt-in check, not a substitute for the database and storage guards.
  def self.enabled?
    Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" &&
      ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] == "1"
  end

  def self.assert_write_context!(record)
    context = ActiveSupport::IsolatedExecutionState[WRITE_CONTEXT]
    unless context && context[:token].equal?(WRITE_TOKEN) && record.shop_id == context[:shop_id] &&
        record.order_id == context[:order_id] && record.delivery_note_id == context[:note_id] &&
        Current.session&.id == context[:session_id] &&
        (!record.respond_to?(:actor_id) || record.actor_id == context[:actor_id])
      raise Pundit::NotAuthorizedError
    end
  end

  # A candidate subquery only: it deliberately does not assert eligibility.
  def self.note_ids_in_period(start_at:, end_at:)
    BillingB2bDeliveryProofAccess.verify!
    raise Ineligible, "Tenant required" unless ActsAsTenant.current_tenant
    unless start_at.respond_to?(:to_time) && end_at.respond_to?(:to_time) && start_at.to_time < end_at.to_time
      raise Ineligible, "Invalid period"
    end

    BillingB2bDeliveryProof.where(actual_at: start_at.to_time...end_at.to_time).select(:delivery_note_id)
  rescue BillingB2bDeliveryProofAccess::Unavailable, ArgumentError, TypeError => error
    raise Ineligible, "Proof period unavailable", cause: error
  end

  # Only synthetic fields and a generated PDF are accepted; there is no file upload.
  def self.record!(note:, actual_at:, items:, request_key:)
    BillingB2bSyntheticIssuance.verify_access!
    validate_key!(request_key)
    instant, offset = BillingB2bDeliveryTime.parse!(actual_at)
    accepted = BillingB2bDeliveryQuantities.normalize!(items)
    raise Invalid, "Too many synthetic lines" if accepted.size > MAX_ITEMS

    blob = nil
    with_note!(note) do |user, locked_note, order|
      customer_name = validate_source!(locked_note, order, accepted)
      raise Invalid, "Future delivery time" if instant > Time.current

      previous = BillingB2bDeliveryProof.find_by(shop_id: order.shop_id, request_key: request_key)
      if previous
        previous_items = proof_items(previous)
        unless previous.delivery_note_id == locked_note.id && previous.order_id == order.id &&
            previous.actor_id == user.id && previous.actual_at == instant && previous.actual_offset_seconds == offset &&
            previous.customer_name == customer_name && previous_items == accepted
          raise Conflict, "Request key already used"
        end
        next previous
      end
      raise Conflict, "A proof already exists for this note" if
        BillingB2bDeliveryProof.exists?(shop_id: order.shop_id, delivery_note_id: locked_note.id)

      bytes = synthetic_pdf(locked_note, order, instant, offset, accepted, customer_name:)
      raise Invalid, "Synthetic document too large" if bytes.bytesize > MAX_BYTES
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(bytes), filename: "synthetic-b2b-delivery-test.pdf",
        content_type: "application/pdf", service_name: "test", identify: false)
      proof = BillingB2bDeliveryProof.create!(shop_id: order.shop_id, order_id: order.id,
        delivery_note_id: locked_note.id, customer_name:,
        actor_id: user.id, blob_id: blob.id, request_key:, actual_at: instant, actual_offset_seconds: offset,
        receiver: RECEIVER, location: LOCATION, reservations: RESERVATIONS, byte_size: bytes.bytesize,
        sha256: Digest::SHA256.hexdigest(bytes))
      accepted.each do |item|
        BillingB2bDeliveryProofItem.create!(shop_id: order.shop_id, order_id: order.id,
          delivery_note_id: locked_note.id, proof_id: proof.id, order_item_id: item.fetch(:order_item_id),
          quantity: item.fetch(:quantity))
      end
      ActiveStorage::Attachment.insert_all!([ { name: "document", record_type: proof.class.base_class.name,
        record_id: proof.id, blob_id: blob.id, created_at: Time.current } ])
      checked_bytes!(proof)
      proof.reload
    end
  rescue BillingB2bDeliveryTime::Invalid, BillingB2bDeliveryQuantities::Invalid => error
    raise Invalid, "Invalid synthetic proof data", cause: error
  rescue StandardError
    # Database rollback does not roll back DiskService writes.
    blob&.service&.delete(blob.key)
    raise
  end

  # No route is exposed. The return value must be shown to the authorized reviewer.
  def self.read_for_review!(note:, request_key:)
    validate_key!(request_key)
    with_note!(note) do |user, locked_note, order|
      proof = find_proof!(locked_note)
      validate_proof!(locked_note, order, proof)
      bytes = checked_bytes!(proof)
      event = append_event!(proof, user, request_key:, action: "view", event_method: "private_view_test")
      Review.new(view_event_id: event.id, bytes: bytes.freeze)
    end
  end

  # The actor explicitly attests to a visual review of the synthetic document.
  def self.verify!(note:, view_event_id:, request_key:)
    validate_key!(request_key)
    raise Invalid, "Invalid review identity" unless valid_id?(view_event_id)

    with_note!(note) do |user, locked_note, order|
      proof = find_proof!(locked_note)
      validate_proof!(locked_note, order, proof)
      event = BillingB2bDeliveryProofEvent.find_by(id: view_event_id, proof_id: proof.id, action: "view",
        actor_id: user.id, shop_id: proof.shop_id, order_id: proof.order_id, delivery_note_id: proof.delivery_note_id)
      raise Invalid, "An authorized prior view is required" unless event
      if BillingB2bDeliveryProofEvent.exists?(shop_id: proof.shop_id, request_key: request_key)
        next append_event!(proof, user, request_key:, action: "verify", event_method: "human_visual_test",
          review_event_id: event.id)
      end

      checked_bytes!(proof)
      raise Conflict, "Contested proof" if events(proof).where(action: "contest").exists?

      append_event!(proof, user, request_key:, action: "verify", event_method: "human_visual_test",
        review_event_id: event.id)
    end
  end

  def self.contest!(note:, reason:, request_key:)
    validate_key!(request_key)
    raise Invalid, "Invalid contest reason" unless CONTEST_REASONS.include?(reason)

    with_note!(note) do |user, locked_note, _order|
      proof = find_proof!(locked_note)
      append_event!(proof, user, request_key:, action: "contest", event_method: "human_report_test", reason:)
    end
  end

  # Caller must already hold Shop then DeliveryNote locks in its open transaction.
  # Reacquisition uses NOWAIT so an incorrect caller cannot wait in inverted order.
  # The caller remains responsible for authorization and for retaining the locks
  # through its own preparation or issuance.
  def self.eligible!(note:)
    eligible_batch!(notes: [ note ]).fetch(note.id)
  end

  # Files are each read and checked; batch-level failures are never filtered.
  def self.eligible_batch!(notes:, skip_ineligible: false)
    BillingB2bDeliveryProofAccess.verify!
    raise ArgumentError unless [ true, false ].include?(skip_ineligible)
    raise Ineligible, "An open transaction is required" unless ApplicationRecord.connection.transaction_open?
    tenant_id = ActsAsTenant.current_tenant&.id
    unless tenant_id && notes.is_a?(Array) && notes.any? &&
        notes.all? { |note| note.is_a?(DeliveryNote) && note.persisted? && note.shop_id == tenant_id } &&
        notes.map(&:id).uniq.size == notes.size
      raise Ineligible.new("Invalid tenant or note selection", code: :invalid_selection)
    end

    shop = Shop.lock("FOR UPDATE NOWAIT").find(tenant_id)
    raise Ineligible, "Shop is closed" if shop.closed_at?
    ids = notes.map(&:id).sort
    locked_notes = DeliveryNote.where(shop_id: tenant_id, id: ids).order(:id).lock("FOR UPDATE NOWAIT").to_a
    missing_note = ids - locked_notes.map(&:id)
    raise Ineligible.new("Delivery note unavailable", note_id: missing_note.first, code: :missing_note) if missing_note.any?

    order_ids = locked_notes.map(&:order_id).uniq.sort
    orders = Order.where(shop_id: tenant_id, id: order_ids).order(:id).lock.index_by(&:id)
    source_items = OrderItem.where(shop_id: tenant_id, order_id: order_ids).order(:id).lock.to_a.group_by(&:order_id)
    proofs = BillingB2bDeliveryProof.where(shop_id: tenant_id, delivery_note_id: ids).to_a.group_by(&:delivery_note_id)
    proof_ids = proofs.values.flatten.map(&:id)
    lines = BillingB2bDeliveryProofItem.where(shop_id: tenant_id, proof_id: proof_ids).to_a.group_by(&:proof_id)
    histories = BillingB2bDeliveryProofEvent.where(shop_id: tenant_id, proof_id: proof_ids).order(:id).to_a.group_by(&:proof_id)
    attachments = ActiveStorage::Attachment.where(record_type: "BillingB2bDeliveryProof", record_id: proof_ids,
      name: "document").pluck(:record_id, :blob_id).group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
    blob_ids = proofs.values.flatten.map(&:blob_id).uniq
    blobs = ActiveStorage::Blob.where(id: blob_ids).index_by(&:id)

    locked_notes.each_with_object({}) do |locked_note, result|
      begin
        candidates = proofs.fetch(locked_note.id, [])
        unless candidates.one?
          raise Ineligible.new("A unique proof is required", note_id: locked_note.id, code: :missing_proof)
        end
        proof = candidates.first
        order = orders.fetch(locked_note.order_id)
        validate_proof!(locked_note, order, proof, item_rows: lines.fetch(proof.id, []),
          source_items: source_items.fetch(order.id, []))
        checked_bytes!(proof, attachments: attachments.fetch(proof.id, []), blob: blobs[proof.blob_id])
        verify_history!(proof, histories.fetch(proof.id, []))
        result[locked_note.id] = proof
      rescue Ineligible => error
        next if skip_ineligible

        raise Ineligible.new(error.message, note_id: locked_note.id, code: error.code), cause: error
      rescue Invalid, BillingB2bDeliveryQuantities::Invalid, KeyError => error
        next if skip_ineligible

        raise Ineligible.new("Proof or file unavailable", note_id: locked_note.id, code: :invalid_proof), cause: error
      end
    end
  rescue BillingB2bDeliveryProofAccess::Unavailable => error
    raise Ineligible, "B2B delivery proof unavailable", cause: error
  end

  def self.verify_history!(proof, history)
    BillingB2bDeliveryProofHistory.validate!(proof:, history:)
  rescue BillingB2bDeliveryProofHistory::Invalid => error
    raise Ineligible.new("Invalid proof history", code: error.code), cause: error
  end
  private_class_method :verify_history!

  def self.with_note!(note)
    BillingB2bDeliveryProofAccess.verify!
    raise Invalid, "Proof mutations require their own top-level transaction" if ApplicationRecord.connection.transaction_open?

    tenant_id = ActsAsTenant.current_tenant&.id
    session_id = Current.session&.id
    actor_id = Current.session&.user_id
    raise Invalid, "Invalid note context" unless tenant_id && session_id && actor_id &&
      note.is_a?(DeliveryNote) && note.persisted? && note.shop_id == tenant_id

    ApplicationRecord.transaction(requires_new: true) do
      user = User.lock("FOR NO KEY UPDATE").find_by(id: actor_id)
      session = Session.lock.find_by(id: session_id, user_id: actor_id)
      raise Pundit::NotAuthorizedError unless user&.active? && session && !session.restricted? &&
        session.selected_shop_id == tenant_id && session.resume!(track_activity: false)

      shop = Shop.lock.find(tenant_id)
      raise Pundit::NotAuthorizedError if shop.closed_at?

      ShopStaffMembership.where(shop_id: tenant_id, user_id: user.id).order(:id).lock.load
      membership_ids = ShopStaffMembership.where(shop_id: tenant_id, user_id: user.id).select(:id)
      ShopStaffPermission.where(shop_id: tenant_id, shop_staff_membership_id: membership_ids).order(:id).lock.load
      access = ShopAccess.for(user:, shop:)
      raise Pundit::NotAuthorizedError unless access &&
        (access.owner? ? user.seller? : access.allows?("deliveries"))

      locked_note = DeliveryNote.where(shop_id: tenant_id).lock.find(note.id)
      order = Order.where(shop_id: tenant_id).lock.find(locked_note.order_id)
      previous_context = ActiveSupport::IsolatedExecutionState[WRITE_CONTEXT]
      raise Invalid, "Nested proof write context" if previous_context

      begin
        ActiveSupport::IsolatedExecutionState[WRITE_CONTEXT] = { token: WRITE_TOKEN, shop_id: tenant_id,
          order_id: order.id, note_id: locked_note.id, actor_id: user.id, session_id: session.id }
        yield user, locked_note, order
      ensure
        ActiveSupport::IsolatedExecutionState[WRITE_CONTEXT] = previous_context
      end
    end
  end
  private_class_method :with_note!

  def self.validate_source!(note, order, accepted, source_items: nil)
    unless note.order_id == order.id && note.shop_id == order.shop_id && note.anonymized_at.nil? &&
        order.anonymized_at.nil? && order.status == "delivered" && order.professional_customer_id &&
        note.professional_customer_id == order.professional_customer_id
      raise Invalid, "A non-anonymized B2B delivery is required"
    end
    customer_name = BillingB2bDeliveryCustomer.name!(note_snapshot: note.snapshot, order_summary: order.summary,
      note_customer_id: note.professional_customer_id, order_customer_id: order.professional_customer_id)
    source_items ||= OrderItem.where(shop_id: order.shop_id, order_id: order.id).order(:id).lock.to_a
    ordered = source_items.map do |item|
      raise Invalid, "Invalid order line identity" unless item.shop_id == order.shop_id && item.order_id == order.id

      { order_item_id: item.id, quantity: item.quantity }
    end
    snapshot = note.snapshot.fetch("items").map do |item|
      { order_item_id: item.fetch("id"), quantity: item.fetch("quantity") }
    end
    BillingB2bDeliveryQuantities.validate_complete!(ordered:, accepted: snapshot)
    BillingB2bDeliveryQuantities.validate_complete!(ordered:, accepted:)
    customer_name
  rescue KeyError, TypeError, NoMethodError, BillingB2bDeliveryQuantities::Invalid, BillingB2bDeliveryCustomer::Invalid => error
    raise Invalid, "Delivery source does not match", cause: error
  end
  private_class_method :validate_source!

  def self.validate_proof!(note, order, proof, item_rows: nil, source_items: nil)
    unless proof.shop_id == order.shop_id && proof.order_id == order.id && proof.delivery_note_id == note.id &&
        proof.receiver == RECEIVER && proof.location == LOCATION && proof.reservations == RESERVATIONS &&
        proof.actual_at && proof.actual_offset_seconds.is_a?(Integer) &&
        proof.actual_offset_seconds.between?(-50_400, 50_400) && (proof.actual_offset_seconds % 60).zero?
      raise Invalid, "Invalid synthetic proof identity"
    end
    customer_name = validate_source!(note, order, proof_items(proof, rows: item_rows), source_items:)
    raise Invalid, "Professional name does not match" unless proof.customer_name == customer_name
  end
  private_class_method :validate_proof!

  def self.proof_items(proof, rows: nil)
    rows ||= BillingB2bDeliveryProofItem.where(proof_id: proof.id, shop_id: proof.shop_id,
      order_id: proof.order_id, delivery_note_id: proof.delivery_note_id).order(:order_item_id).to_a
    BillingB2bDeliveryQuantities.normalize!(rows.map do |item|
      unless item.proof_id == proof.id && item.shop_id == proof.shop_id && item.order_id == proof.order_id &&
          item.delivery_note_id == proof.delivery_note_id
        raise Invalid, "Invalid proof line identity"
      end
      { order_item_id: item.order_item_id, quantity: item.quantity }
    end)
  end
  private_class_method :proof_items

  def self.checked_bytes!(proof, attachments: nil, blob: :query)
    require "pdf/reader"
    attachments ||= ActiveStorage::Attachment.where(record_type: "BillingB2bDeliveryProof", record_id: proof.id,
      name: "document").pluck(:blob_id)
    blob = ActiveStorage::Blob.find_by(id: proof.blob_id) if blob == :query
    unless attachments == [ proof.blob_id ] && blob && blob.service_name == "test" &&
        blob.content_type == "application/pdf" && proof.byte_size.between?(1, MAX_BYTES) &&
        blob.byte_size == proof.byte_size
      raise Invalid, "Synthetic document unavailable"
    end

    bytes = +"".b
    blob.download do |chunk|
      raise Invalid, "Synthetic document too large" if bytes.bytesize + chunk.bytesize > MAX_BYTES
      bytes << chunk
    end
    unless bytes.bytesize == proof.byte_size &&
        ActiveSupport::SecurityUtils.secure_compare(Digest::SHA256.hexdigest(bytes), proof.sha256)
      raise Invalid, "Synthetic document integrity mismatch"
    end
    pages = PDF::Reader.new(StringIO.new(bytes)).pages
    text = pages.map(&:text).join("\n")
    raise Invalid, "Synthetic signed document missing" unless pages.any? &&
      text.include?(MARKER) && text.include?(SIGNATURE) &&
      BillingB2bDeliveryCustomer.present_in_pdf_text?(text:, name: proof.customer_name)

    bytes
  rescue ActiveStorage::FileNotFoundError, IOError, SystemCallError, PDF::Reader::MalformedPDFError,
      PDF::Reader::UnsupportedFeatureError => error
    raise Invalid, "Synthetic document unreadable", cause: error
  end
  private_class_method :checked_bytes!

  def self.synthetic_pdf(note, order, instant, offset, items, customer_name:)
    pdf = Prawn::Document.new
    pdf.font(Rails.root.join("vendor/fonts/DejaVuSans.ttf").to_s)
    unless customer_name.each_char.all? { |character| character.match?(/[[:space:]]/u) || pdf.font.glyph_present?(character) }
      raise Invalid, "Professional name cannot be displayed"
    end
    pdf.text(MARKER)
    pdf.text("B2B TEST - NOTE #{note.id} - ORDER #{order.id}")
    pdf.text("CUSTOMER #{customer_name}")
    pdf.text("DELIVERY #{instant.getlocal(offset).iso8601(6)}")
    pdf.text(RECEIVER)
    pdf.text(LOCATION)
    pdf.text(RESERVATIONS)
    items.each { |item| pdf.text("ITEM #{item.fetch(:order_item_id)} - QUANTITY #{item.fetch(:quantity)}") }
    pdf.text(SIGNATURE)
    pdf.render.b
  end
  private_class_method :synthetic_pdf

  def self.find_proof!(note)
    BillingB2bDeliveryProof.find_by!(shop_id: note.shop_id, order_id: note.order_id, delivery_note_id: note.id)
  end
  private_class_method :find_proof!

  def self.events(proof)
    BillingB2bDeliveryProofEvent.where(proof_id: proof.id, shop_id: proof.shop_id, order_id: proof.order_id,
      delivery_note_id: proof.delivery_note_id)
  end
  private_class_method :events

  def self.append_event!(proof, user, request_key:, action:, event_method:, review_event_id: nil, reason: nil)
    attributes = { shop_id: proof.shop_id, order_id: proof.order_id, delivery_note_id: proof.delivery_note_id,
      proof_id: proof.id, actor_id: user.id, request_key:, action:, event_method:, review_event_id:, reason: }
    previous = BillingB2bDeliveryProofEvent.find_by(shop_id: proof.shop_id, request_key:)
    if previous
      raise Conflict, "Request key already used" unless attributes.all? { |key, value| previous.public_send(key) == value }
      return previous
    end
    raise Conflict, "Visual review already recorded" if action == "verify" && events(proof).where(action: "verify").exists?

    BillingB2bDeliveryProofEvent.create!(attributes).reload
  end
  private_class_method :append_event!

  def self.validate_key!(key)
    raise Invalid, "Invalid request key" unless key.is_a?(String) && UUID.match?(key)
  end
  private_class_method :validate_key!

  def self.valid_id?(value)
    value.is_a?(Integer) && value.between?(1, 9_223_372_036_854_775_807)
  end
  private_class_method :valid_id?
end
