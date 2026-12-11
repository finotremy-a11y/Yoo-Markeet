class PlatformExportAuthorizationWorkflow
  class Invalid < StandardError; end
  class InvalidTransition < Invalid; end
  class ScopeChanged < Invalid; end

  ExpiredEntry = Data.define(:id, :status, :deadline)
  ExpiredPage = Data.define(:pagination, :entries)

  SOURCE_MODELS = {
    "order" => Order,
    "delivery_note" => DeliveryNote,
    "invoice_draft_version" => InvoiceDraftVersion
  }.freeze

  def self.submit!(actor:, sources:, purpose:, recipient:, reason:, previous_authorization_id: nil)
    new(actor:, reason:).submit!(sources:, purpose:, recipient:, previous_authorization_id:)
  end

  def self.decide!(actor:, authorization_id:, decision:, scope_digest:, reason:)
    new(actor:, reason:).decide!(authorization_id:, decision:, scope_digest:)
  end

  def self.expire!(actor:, authorization_id:, reason:)
    new(actor:, reason:).expire!(authorization_id:)
  end

  def self.revoke!(actor:, authorization_id:, reason:)
    new(actor:, reason:).revoke!(authorization_id:)
  end

  def self.consume!(actor:, authorization_id:, scope_digest:, reason:)
    new(actor:, reason:).consume!(authorization_id:, scope_digest:)
  end

  def self.expired_page!(actor:, page:, reason:)
    new(actor:, reason:).expired_page!(page:)
  end

  def self.mark_uncertain!(actor:, authorization_id:, reason:)
    new(actor:, reason:).mark_uncertain!(authorization_id:)
  end

  def self.review!(actor:, authorization_id:, reason:)
    new(actor:, reason:).review!(authorization_id:)
  end

  def self.resolve!(actor:, authorization_id:, outcome:, reason:, non_restitution_evidence: nil)
    new(actor:, reason:).resolve!(authorization_id:, outcome:, non_restitution_evidence:)
  end

  def initialize(actor:, reason:)
    @actor = actor
    @reason = text!(reason, "reason", 500)
  end

  def submit!(sources:, purpose:, recipient:, previous_authorization_id:)
    purpose = text!(purpose, "purpose", 2000)
    recipient = text!(recipient, "recipient", 500)
    unless sources.is_a?(Array) && sources.any? &&
        sources.all? { |source| SOURCE_MODELS.value?(source.class) && source.persisted? } &&
        sources.map { |source| [ source.class.name, source.id ] }.uniq.size == sources.size
      raise Invalid, "A unique selection of persisted sources is required"
    end

    transaction do
      previous = if previous_authorization_id
        PlatformExportAuthorization.lock.find_by(id: previous_authorization_id, shop_id: @shop.id)
      end
      if previous_authorization_id && (!previous || previous.closed_at.nil?)
        raise Invalid, "The previous authorization must be closed and belong to this shop"
      end

      selected = sources.map { |source| load_source!(source.class, source.id) }
      items = selected.map do |source|
        {
          source_type: SOURCE_MODELS.key(source.class), source_id: source.id,
          source_reference: SecureRandom.uuid, snapshot_digest: source_digest(source),
          invoice_draft_id: source.is_a?(InvoiceDraftVersion) ? source.invoice_draft_id : nil
        }
      end
      now = Time.current
      authorization = PlatformExportAuthorization.create!(
        shop: @shop, requested_by: @actor, previous_authorization: previous,
        previous_shop_id: previous&.shop_id, purpose:, recipient:, status: "pending",
        scope_version: 1, scope_digest: scope_digest(purpose, recipient, items),
        submitted_at: now, pending_expires_at: now + 168.hours
      )
      items.each do |item|
        authorization.items.create!(
          shop: @shop, source_type: item.fetch(:source_type), source_shop_id: @shop.id,
          PlatformExportAuthorizationItem::SOURCE_ID_COLUMNS.fetch(item.fetch(:source_type)) => item.fetch(:source_id),
          invoice_draft_id: item[:invoice_draft_id], source_reference: item.fetch(:source_reference),
          snapshot_digest: item.fetch(:snapshot_digest)
        )
      end
      record!(authorization, "submission", { "reason" => @reason })
      authorization
    end
  end

  def decide!(authorization_id:, decision:, scope_digest:)
    raise Invalid, "Decision must be approved or refused" unless %w[approved refused].include?(decision)

    transaction do
      authorization = lock_authorization!(authorization_id)
      now = Time.current
      require_state!(authorization, "pending", authorization.pending_expires_at, now)
      require_scope_digest!(authorization, scope_digest)
      verify_scope!(authorization) if decision == "approved"
      authorization.update!(
        status: decision, decided_by: @actor, decided_at: now, decision_reason: @reason,
        authorization_expires_at: decision == "approved" ? now + 24.hours : nil,
        closed_at: decision == "refused" ? now : nil,
        closure_reason: decision == "refused" ? @reason : nil
      )
      record!(authorization, "decision", { "decision" => decision, "reason" => @reason })
      authorization
    end
  end

  def expire!(authorization_id:)
    transaction do
      authorization = lock_authorization!(authorization_id)
      now = Time.current
      deadline = case authorization.status
      when "pending" then authorization.pending_expires_at
      when "approved" then authorization.authorization_expires_at
      end
      raise InvalidTransition, "Authorization is not expired" unless deadline && now >= deadline

      authorization.update!(status: "expired", closed_at: now, closure_reason: @reason)
      record!(authorization, "expiration", { "reason" => @reason })
      authorization
    end
  end

  def revoke!(authorization_id:)
    transaction do
      authorization = lock_authorization!(authorization_id)
      now = Time.current
      require_state!(authorization, "approved", authorization.authorization_expires_at, now)
      authorization.update!(
        status: "revoked", revoked_by: @actor, revoked_at: now, revocation_reason: @reason,
        closed_at: now, closure_reason: @reason
      )
      record!(authorization, "revocation", { "reason" => @reason })
      authorization
    end
  end

  def consume!(authorization_id:, scope_digest:)
    transaction do
      authorization = lock_authorization!(authorization_id)
      now = Time.current
      require_state!(authorization, "approved", authorization.authorization_expires_at, now)
      require_scope_digest!(authorization, scope_digest)
      verify_scope!(authorization)
      attempt = authorization.attempts.create!(
        shop: @shop, attempt_key: SecureRandom.uuid, status: "reserved", reserved_at: now
      )
      authorization.update!(status: "consumed", consumed_at: now)
      record!(authorization, "reservation", { "reason" => @reason, "attempt_key" => attempt.attempt_key }, attempt:)
      attempt
    end
  end

  def expired_page!(page:)
    raise Invalid, "Invalid page" unless page.is_a?(Integer) && page.positive?

    transaction do
      now = Time.current
      pending = PlatformExportAuthorization.where(shop_id: @shop.id, status: "pending", pending_expires_at: ..now)
      approved = PlatformExportAuthorization.where(shop_id: @shop.id, status: "approved", authorization_expires_at: ..now)
      scope = pending.or(approved)
      pagination = Pagy::Offset.new(count: scope.count, page:, limit: 20)
      records = pagination.records(scope.select(:id, :status, :pending_expires_at, :authorization_expires_at).order(:id)).to_a
      PlatformAdminAccessLog.create!(actor: @actor, subject_type: "PlatformExportAuthorizationPage",
        subject_id: "#{@shop.id}:#{page}", reason: @reason)
      records.each { |record| PlatformAdminAccessLog.record_access!(actor: @actor, subject: record, reason: @reason) }
      entries = records.map do |record|
        deadline = record.status == "pending" ? record.pending_expires_at : record.authorization_expires_at
        ExpiredEntry.new(id: record.id, status: record.status, deadline:)
      end
      ExpiredPage.new(pagination:, entries:)
    end
  end

  def mark_uncertain!(authorization_id:)
    transaction do
      authorization, attempt = lock_open_attempt!(authorization_id, "reserved")
      # This timestamp records the uncertainty observation, not delivery.
      attempt.update!(status: "uncertain", finished_at: Time.current)
      record!(authorization, "result", { "reason" => @reason, "result" => "uncertain" }, attempt:)
      attempt
    end
  end

  def review!(authorization_id:)
    transaction do
      authorization, attempt = lock_open_attempt!(authorization_id, "uncertain")
      record!(authorization, "review", { "reason" => @reason }, attempt:)
    end
  end

  def resolve!(authorization_id:, outcome:, non_restitution_evidence:)
    raise Invalid, "Unsupported resolution outcome" unless %w[not_restituted indeterminate].include?(outcome)
    if outcome == "not_restituted"
      non_restitution_evidence = text!(non_restitution_evidence, "non-restitution evidence", 500)
    elsif !non_restitution_evidence.nil?
      raise Invalid, "Non-restitution evidence does not apply to an indeterminate outcome"
    end

    transaction do
      authorization, attempt = lock_open_attempt!(authorization_id, "uncertain")
      now = Time.current
      review = authorization.events.where(platform_export_attempt_id: attempt.id, action: "review",
        scope_digest: authorization.scope_digest, occurred_at: attempt.finished_at..now)
        .order(id: :desc).first
      raise InvalidTransition, "A documented review is required" unless review

      attempt.update!(status: "resolved", reviewed_at: review.occurred_at, resolved_at: now,
        resolved_by: @actor, resolution_outcome: outcome, resolution_reason: @reason)
      authorization.update!(closed_at: now, closure_reason: @reason)
      evidence = { "reason" => @reason, "outcome" => outcome, "review_event_id" => review.id }
      evidence["non_restitution_evidence"] = non_restitution_evidence if non_restitution_evidence
      record!(authorization, "resolution", evidence, attempt:)
      record!(authorization, "closure", evidence, attempt:)
      attempt
    end
  end

  private
    def transaction
      tenant = ActsAsTenant.current_tenant
      raise Pundit::NotAuthorizedError unless tenant && @actor&.id && Current.session&.id

      PlatformExportAuthorization.transaction(requires_new: true) do
        @actor = User.lock("FOR NO KEY UPDATE").find_by(id: @actor.id)
        @session = Session.lock.find_by(id: Current.session.id, user_id: @actor&.id)
        now = Time.current
        unless @actor&.active? && @actor.platform_admin? && @session && !@session.restricted? &&
            @session.created_at > now - Session::ADMIN_MAX_AGE &&
            (@session.last_activity_at || @session.created_at) > now - Session::ADMIN_IDLE_TIMEOUT &&
            @session.mfa_verified_at && @session.mfa_verified_at <= now &&
            @session.mfa_verified_at > now - Session::ADMIN_IDLE_TIMEOUT
          raise Pundit::NotAuthorizedError
        end
        @shop = Shop.lock.find(tenant.id)
        yield
      end
    end

    def lock_authorization!(id)
      PlatformExportAuthorization.lock.find_by!(id:, shop_id: @shop.id)
    end

    def lock_open_attempt!(authorization_id, status)
      authorization = lock_authorization!(authorization_id)
      raise InvalidTransition, "The dossier is not open and consumed" unless authorization.status == "consumed" && authorization.closed_at.nil?

      attempt = authorization.attempts.lock.find_by(status:)
      raise InvalidTransition, "The attempt is not in the required state" unless attempt

      [ authorization, attempt ]
    end

    def load_source!(model, id)
      source = model.lock.find_by(id:, shop_id: @shop.id)
      unavailable = source.nil? || (source.respond_to?(:anonymized_at) && source.anonymized_at.present?) ||
        (source.respond_to?(:redacted_at) && source.redacted_at.present?)
      raise ScopeChanged, "Source missing, outside tenant or redacted" if unavailable

      source
    end

    def verify_scope!(authorization)
      raise ScopeChanged, "Unsupported scope version" unless authorization.scope_version == 1

      items = authorization.items.order(:id).lock.to_a
      raise ScopeChanged, "Empty selection" if items.empty?

      descriptors = items.map do |item|
        model = SOURCE_MODELS.fetch(item.source_type)
        source_id = item.public_send(PlatformExportAuthorizationItem::SOURCE_ID_COLUMNS.fetch(item.source_type))
        raise ScopeChanged, "Source detached" if source_id.nil? || item.source_unavailable_at.present?

        source = load_source!(model, source_id)
        raise ScopeChanged, "Source changed" unless item.snapshot_digest == source_digest(source)
        {
          source_type: item.source_type, source_id:, source_reference: item.source_reference,
          snapshot_digest: item.snapshot_digest, invoice_draft_id: item.invoice_draft_id
        }
      end
      expected = scope_digest(authorization.purpose, authorization.recipient, descriptors)
      raise ScopeChanged, "Authorization scope changed" unless ActiveSupport::SecurityUtils.secure_compare(authorization.scope_digest, expected)
    end

    def source_digest(source)
      data = { "record" => source.attributes }
      data["items"] = source.order_items.order(:id).map(&:attributes) if source.is_a?(Order)
      Digest::SHA256.hexdigest(ActiveSupport::JSON.encode(canonical(data)))
    end

    def scope_digest(purpose, recipient, items)
      scope = {
        version: 1, shop_id: @shop.id, purpose:, recipient:,
        items: items.sort_by { |item| [ item.fetch(:source_type), item.fetch(:source_id) ] }
      }
      Digest::SHA256.hexdigest(ActiveSupport::JSON.encode(canonical(scope)))
    end

    def canonical(value)
      case value
      when Hash then value.stringify_keys.sort.to_h.transform_values { |nested| canonical(nested) }
      when Array then value.map { |nested| canonical(nested) }
      else value
      end
    end

    def require_state!(authorization, state, deadline, now)
      raise InvalidTransition, "Authorization is not usable" unless authorization.status == state && deadline && now < deadline
    end

    def require_scope_digest!(authorization, digest)
      unless digest.is_a?(String) && digest.bytesize == 64 &&
          ActiveSupport::SecurityUtils.secure_compare(authorization.scope_digest, digest)
        raise ScopeChanged, "The confirmed scope does not match"
      end
    end

    def record!(authorization, action, evidence, attempt: nil)
      evidence = evidence.merge("attempt_key" => attempt.attempt_key) if attempt
      authorization.events.create!(
        shop: @shop, actor: @actor, actor_type: "user", actor_role: "platform_admin",
        actor_reference: PlatformExportAuthorizationEvent.actor_reference_for(actor: @actor, authorization:),
        platform_export_attempt: attempt, attempt_authorization_id: attempt&.platform_export_authorization_id,
        attempt_shop_id: attempt&.shop_id, action:, occurred_at: Time.current,
        scope_digest: authorization.scope_digest, evidence_version: 1,
        evidence: evidence.merge("mfa_verified_at" => @session.mfa_verified_at.utc.iso8601(6))
      )
      PlatformAdminAccessLog.record_access!(actor: @actor, subject: authorization, reason: @reason)
    end

    def text!(value, name, maximum)
      raise Invalid, "#{name} is required" unless value.is_a?(String)

      value = value.strip
      raise Invalid, "#{name} is required" if value.empty? || value.length > maximum

      value
    end
end
