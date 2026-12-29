require "digest"

class BillingEmailLab
  class Unavailable < StandardError; end
  class Invalid < StandardError; end
  class AmbientTransaction < StandardError; end
  class EnqueueFailed < StandardError; end

  CUTOFF = Date.new(2027, 9, 1)
  ELIGIBILITY_FIELDS = %w[issuer_category issuer_established recipient_kind recipient_established recipient_taxable
    operation consent evidence review_on].freeze

  def self.enabled?
    Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" &&
      BillingFeature.enabled? && Rails.configuration.x.billing_mail_lab_enabled == true
  end

  def self.register!(actor:, document_id:, file_id:, contact_id:, request_key:, eligibility:)
    register_request!(actor:, document_id:, file_id:, contact_id:, request_key:, eligibility:,
      file_kind: "synthetic_payload", credit_simulation: false)
  end

  def self.register_original!(actor:, document_id:, file_id:, contact_id:, request_key:, eligibility:, recipient_confirmed:)
    require_lab!
    raise Invalid unless recipient_confirmed == true

    register_request!(actor:, document_id:, file_id:, contact_id:, request_key:, eligibility:,
      file_kind: "synthetic_original_pdf", credit_simulation: false)
  end

  def self.register_credit_simulation!(actor:, document_id:, file_id:, contact_id:, request_key:, eligibility:, recipient_confirmed:)
    require_lab!
    raise Invalid unless recipient_confirmed == true

    register_request!(actor:, document_id:, file_id:, contact_id:, request_key:, eligibility:,
      file_kind: "synthetic_original_pdf", credit_simulation: true)
  end

  def self.register_request!(actor:, document_id:, file_id:, contact_id:, request_key:, eligibility:, file_kind:, credit_simulation:)
    require_lab!
    BillingWorkflow.send(:validate_key!, request_key)
    validate_eligibility!(eligibility, allow_unsupported_issuer: file_kind == "synthetic_original_pdf")
    InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      require_lab!
      BillingWorkflow.send(:require_locked_session!)
      document = BillingDocument.lock.find(document_id)
      policy = BillingDocumentPolicy.new(user, document)
      raise Pundit::NotAuthorizedError unless credit_simulation ? policy.retry_simulation? : policy.email?
      raise Invalid unless document.kind == "credit" if credit_simulation

      customer_id = credit_simulation ? credit_customer_id!(document:, shop:) : document.invoice_draft.professional_customer_id
      InvoiceDraftAccessLock.lock_customer!(shop_id: shop.id, customer_id:, user_id: user.id)
      contact = ProfessionalContact.lock.find_by!(id: contact_id, shop_id: shop.id, professional_customer_id: customer_id,
        archived_at: nil)
      raise Invalid unless contact.functions.include?("billing") && synthetic_address?(contact.email_address)

      file = BillingDocumentFile.find_by!(id: file_id, billing_document_id: document.id, shop_id: shop.id)
      raise Invalid unless file.kind == file_kind

      file.verified_bytes!
      validate_dates!(eligibility, document:) unless file_kind == "synthetic_original_pdf"
      existing = BillingEmailDelivery.find_by(request_key:)
      attributes = { billing_document_id: document.id, billing_document_file_id: file.id, professional_contact_id: contact.id,
        professional_customer_id: customer_id, actor_id: user.id, recipient_digest: Digest::SHA256.hexdigest(contact.email_address),
        eligibility: eligibility.stringify_keys }
      unlinked_requests = BillingEmailDelivery.where(billing_document_id: document.id, correlation_id: nil)
        .where.not(id: BillingEmailChannelEvaluation.where(stage: "request", decision: "blocked").select(:billing_email_delivery_id))
      raise Invalid if credit_simulation && unlinked_requests.exists?
      if existing
        same_request = attributes.all? { |key, value| existing.public_send(key) == value }
        same_context = existing.correlation_id.nil? || existing.request_session_id == Current.session.id &&
          existing.shop_context_version == Current.session.shop_context_version
        raise Invalid unless same_request && same_context

        next existing
      end
      raise Invalid if BillingEmailDelivery.where(billing_document_id: document.id,
        status: %w[pending simulating simulated_unknown simulated_accepted]).exists?
      previous = BillingEmailDelivery.where(billing_document_id: document.id)
      raise Invalid if BillingIncident.where(billing_email_delivery_id: previous.select(:id),
        kind: %w[job_failed delivery_uncertain]).exists?
      raise Invalid if file_kind == "synthetic_original_pdf" && previous.where.not(correlation_id: nil).exists?

      assessment = if file_kind == "synthetic_original_pdf"
        BillingEmailChannelEligibility.assess!(document:, contact:, customer_id:,
          recipient_digest: attributes.fetch(:recipient_digest), eligibility:)
      end
      if assessment&.decision == "allowed"
        attributes[:request_session_id] = Current.session.id
        attributes[:shop_context_version] = Current.session.shop_context_version
        attributes[:correlation_id] = SecureRandom.uuid
        attributes[:recipient_confirmed_at] = Time.current
      elsif assessment
        attributes[:status] = "blocked"
        attributes[:last_error_code] = "channel:#{assessment.reason_code}"
      end
      request = BillingEmailDelivery.create!(shop:, request_key:, **attributes)
      if file_kind == "synthetic_original_pdf"
        BillingEmailChannelEligibility.record!(delivery: request, stage: "request", assessment:)
        if assessment.decision == "allowed"
          authorization = BillingExecutionAuthorization.create!(shop:, billing_document: document, billing_email_delivery: request)
          BillingLocalSimulation.create!(shop:, billing_document: document, billing_email_delivery: request,
            billing_execution_authorization: authorization)
          BillingEmailEnqueueReservation.create!(shop:, billing_document: document, billing_email_delivery: request,
            billing_execution_authorization: authorization, job_uuid: SecureRandom.uuid)
        end
      end
      request
    end
  end
  private_class_method :register_request!

  def self.enqueue_original!(actor:, delivery_id:)
    require_lab!
    raise AmbientTransaction if ActiveRecord::Base.connection.transaction_open?
    job = InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      require_lab!
      BillingWorkflow.send(:require_locked_session!)
      request = BillingEmailDelivery.lock.find(delivery_id)
      raise Invalid unless request.status == "pending" && request.actor_id == user.id &&
        request.request_session_id == Current.session.id && request.shop_context_version == Current.session.shop_context_version &&
        request.correlation_id.present? && request.resend_email_id.nil? && !request.billing_email_delivery_events.exists?
      raise Invalid if BillingIncident.where(billing_email_delivery_id: request.id,
        kind: %w[eligibility_expired job_failed delivery_uncertain]).exists?
      raise Pundit::NotAuthorizedError unless BillingDocumentPolicy.new(user, request.billing_document).retry_simulation?

      authorization = BillingExecutionAuthorization.find_by!(billing_email_delivery: request)
      BillingExecutionWorkflow.verify!(request:, authorization_id: authorization.id)
      raise Invalid unless BillingLocalSimulation.exists?(billing_email_delivery: request,
        billing_execution_authorization: authorization, billing_document_id: request.billing_document_id)

      file, = revalidate!(request:, user:, shop:, file_kind: "synthetic_original_pdf")
      file.verified_bytes!
      reservation = BillingEmailEnqueueReservation.lock.find_by(billing_execution_authorization: authorization,
        billing_email_delivery: request, billing_document_id: request.billing_document_id)
      raise Invalid unless reservation && reservation.enqueue_reserved_at.nil? && reservation.started_at.nil?
      queued_job = BillingResendDeliveryJob.new(shop.id, request.id, authorization.id)
      queued_job.job_id = reservation.job_uuid
      reservation.update!(enqueue_reserved_at: Time.current)
      queued_job
    end

    raise EnqueueFailed unless job.enqueue && job.successfully_enqueued?

    job
  end

  def self.credit_customer_id!(document:, shop:)
    raise Invalid unless document.kind == "credit" && document.shop_id == shop.id && document.original_kind == "invoice"

    invoice = BillingDocument.lock.find_by(id: document.original_invoice_id, shop_id: shop.id, kind: "invoice")
    draft = invoice && InvoiceDraft.lock.find_by(id: invoice.invoice_draft_id, shop_id: shop.id)
    raise Invalid unless invoice && draft&.professional_customer_id && invoice.billing_issuer_id == document.billing_issuer_id &&
      invoice.issued_on.is_a?(Date) && document.issued_on.is_a?(Date) && invoice.issued_on <= document.issued_on &&
      invoice.legal_snapshot.is_a?(Hash) && invoice.legal_snapshot.present? &&
      document.legal_snapshot.is_a?(Hash) && document.legal_snapshot.present?

    draft.professional_customer_id
  end

  def self.simulate!(actor:, delivery_id:, outcome:)
    require_lab!
    raise AmbientTransaction if ActiveRecord::Base.connection.transaction_open?
    raise ArgumentError unless %w[accepted failed unknown].include?(outcome)

    bytes = nil
    delivery = InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      require_lab!
      BillingWorkflow.send(:require_locked_session!)
      request = BillingEmailDelivery.lock.find(delivery_id)
      raise Invalid unless request.status == "pending" && request.actor_id == user.id

      file, = revalidate!(request:, user:, shop:, file_kind: "synthetic_payload")
      bytes = file.verified_bytes!.b.dup.freeze
      request.update!(status: "simulating", attempted_at: Time.current)
      request
    end

    BillingEmailDelivery.transaction do
      locked = BillingEmailDelivery.lock.find(delivery.id)
      raise Invalid unless locked.status == "simulating"

      locked.update!(status: "simulated_#{outcome}")
    end
    bytes
  end

  def self.revalidate!(request:, user:, shop:, file_kind:)
    raise Invalid if file_kind == "synthetic_original_pdf" && request.recipient_confirmed_at.nil?

    document = BillingDocument.lock.find(request.billing_document_id)
    policy = BillingDocumentPolicy.new(user, document)
    permitted = document.kind == "credit" && file_kind == "synthetic_original_pdf" ? policy.retry_simulation? : policy.email?
    raise Pundit::NotAuthorizedError unless permitted
    if document.kind == "credit"
      raise Invalid unless credit_customer_id!(document:, shop:) == request.professional_customer_id
    end

    InvoiceDraftAccessLock.lock_customer!(shop_id: shop.id, customer_id: request.professional_customer_id, user_id: user.id)
    contact = ProfessionalContact.lock.find_by!(id: request.professional_contact_id, shop_id: shop.id,
      professional_customer_id: request.professional_customer_id, archived_at: nil)
    unless contact.functions.include?("billing") && synthetic_address?(contact.email_address) &&
        ActiveSupport::SecurityUtils.secure_compare(Digest::SHA256.hexdigest(contact.email_address), request.recipient_digest)
      raise Invalid
    end
    validate_eligibility!(request.eligibility)
    validate_dates!(request.eligibility, document:)
    file = BillingDocumentFile.find_by!(id: request.billing_document_file_id, billing_document_id: document.id, shop_id: shop.id)
    raise Invalid unless file.kind == file_kind

    [ file, contact ]
  end
  private_class_method :revalidate!

  def self.validate_eligibility!(value, allow_unsupported_issuer: false)
    raise Invalid unless value.is_a?(Hash) && value.keys.map(&:to_s).sort == ELIGIBILITY_FIELDS.sort

    data = value.stringify_keys
    valid_issuer = if allow_unsupported_issuer
      data["issuer_category"].is_a?(String) && data["issuer_category"].present? && data["issuer_category"].length <= 32
    else
      %w[micro sme].include?(data["issuer_category"])
    end
    unless valid_issuer && data["issuer_established"] == true &&
        data["recipient_kind"] == "professional" && data["recipient_established"] == true &&
        data["recipient_taxable"] == true && data["operation"] == "domestic_goods" && data["consent"] == true &&
        data["evidence"].is_a?(String) && data["evidence"].strip.present? && data["evidence"].length <= 200
      raise Invalid
    end
    parse_date!(data["review_on"])
  end
  private_class_method :validate_eligibility!

  def self.validate_dates!(value, document:)
    review = parse_date!(value.stringify_keys.fetch("review_on"))
    today = Time.current.in_time_zone("Paris").to_date
    raise Invalid unless document.issued_on.is_a?(Date) && document.issued_on <= today && document.issued_on < CUTOFF &&
      today < CUTOFF && today < review && review < CUTOFF
  end
  private_class_method :validate_dates!

  def self.parse_date!(value)
    raise Invalid unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)

    Date.iso8601(value)
  rescue Date::Error
    raise Invalid
  end
  private_class_method :parse_date!

  def self.synthetic_address?(address)
    address.is_a?(String) && address.end_with?(".invalid") && URI::MailTo::EMAIL_REGEXP.match?(address)
  end
  private_class_method :synthetic_address?

  def self.require_lab!
    raise Unavailable unless enabled?
  end
  private_class_method :require_lab!
end
