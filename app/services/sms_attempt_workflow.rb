require "securerandom"

class SmsAttemptWorkflow
  class InvalidRequest < StandardError; end
  class IneligibleContact < StandardError; end
  class DuplicateEmission < StandardError; end
  class Uncertain < StandardError; end
  class Contradiction < StandardError; end
  class VerificationLimitExceeded < StandardError; end

  PreparedAttempt = Data.define(:attempt, :callback_token)
  PROVIDER_RANK = { "accepted" => 0, "queued" => 1, "sending" => 2, "sent" => 3,
    "delivered" => 4, "undelivered" => 4, "failed" => 4, "canceled" => 4 }.freeze

  def initialize(gateway:, hmac_key:, public_callback_url:)
    @gateway = gateway
    @hmac_key = hmac_key
    @public_callback_url = public_callback_url
  end

  def prepare_verification!(actor:, contact:, budget_period:, idempotency_key:, max_cost_units:)
    prepare_attempt(actor:, contact:, budget_period:, idempotency_key:, max_cost_units:,
      operation: "verification_start", request_digest: nil, require_delivery_consent: false,
      callback_token: nil)
  end

  def prepare_delivery!(actor:, contact:, budget_period:, idempotency_key:, max_cost_units:, body:)
    validate_body!(body)
    callback_token = SecureRandom.urlsafe_base64(32, false)
    SmsCallbackUrl.build(public_callback_url: @public_callback_url, correlation_token: callback_token)
    request_digest = SmsSecurity.digest(key: @hmac_key, value: body)
    prepare_attempt(actor:, contact:, budget_period:, idempotency_key:, max_cost_units:,
      operation: "delivery", request_digest:, require_delivery_consent: true, callback_token:)
  end

  def start_verification!(prepared:)
    ensure_offline_test!
    attempt = claim!(prepared, claimed_by: "offline_test")
    response_error = nil
    response = nil

    with_current_contact(attempt, delivery: false) do |contact|
      begin
        response = @gateway.start_verification(phone_number: contact.phone_number)
      rescue TwilioSmsGateway::Rejected => error
        response_error = error
        reject!(attempt)
      rescue TwilioSmsGateway::Uncertain => error
        response_error = error
        mark_uncertain!(attempt)
      rescue TwilioSmsGateway::InvalidRequest, TwilioSmsGateway::Disabled => error
        response_error = error
        reject!(attempt)
      rescue StandardError => error
        response_error = error
        mark_uncertain!(attempt)
      end
    end
    raise response_error if response_error

    update_provider_response!(attempt, response, verification: true)
  end

  def check_verification!(actor:, contact:, verification_attempt:, budget_period:, idempotency_key:, code:)
    ensure_offline_test!
    contact = UserPhoneContact.find_by(id: contact&.id)
    unless actor && contact && verification_attempt&.operation == "verification_start" &&
        verification_attempt.user_id == actor.id && verification_attempt.user_phone_contact_id == contact.id &&
        verification_attempt.contact_revision == contact.revision &&
        verification_attempt.provider_reference.present?
      raise IneligibleContact
    end

    prepared = prepare_attempt(actor:, contact:, budget_period:, idempotency_key:, max_cost_units: nil,
      operation: "verification_check", request_digest: SmsSecurity.digest(key: @hmac_key, value: code),
      require_delivery_consent: false, callback_token: nil, related_attempt: verification_attempt,
      expected_contact_revision: verification_attempt.contact_revision)
    attempt = claim!(prepared, claimed_by: "offline_test")
    response_error = nil
    response = nil

    with_current_contact(attempt, delivery: false, verification_start: verification_attempt) do |locked_contact, challenge|
      begin
        response = @gateway.check_verification(reference: challenge.provider_reference, code:)
        update_provider_response!(attempt, response, verification: true)
        if response.status == "approved"
          challenge.update!(status: "approved", provider_status: "approved", completed_at: Time.current)
          locked_contact.update!(verified_at: Time.current)
        elsif response.status != "pending"
          challenge.update!(status: "failed", completed_at: Time.current)
        end
      rescue TwilioSmsGateway::Rejected => error
        response_error = error
        reject!(attempt)
      rescue TwilioSmsGateway::Uncertain => error
        response_error = error
        mark_uncertain!(attempt)
        challenge.update!(status: "uncertain")
      rescue TwilioSmsGateway::InvalidRequest, TwilioSmsGateway::Disabled => error
        response_error = error
        reject!(attempt)
      rescue StandardError => error
        response_error = error
        mark_uncertain!(attempt)
        challenge.update!(status: "uncertain")
      end
    end
    raise response_error if response_error

    attempt.reload
  end

  def dispatch_delivery!(prepared:, body:, claimed_by: "offline_test")
    ensure_offline_test!
    validate_body!(body)
    attempt = prepared.attempt
    raise DuplicateEmission unless prepared.callback_token.present? && attempt.operation == "delivery" &&
      attempt.request_digest == SmsSecurity.digest(key: @hmac_key, value: body) &&
      attempt.callback_token_digest == SmsSecurity.digest(key: @hmac_key, value: prepared.callback_token)

    claim!(prepared, claimed_by:)
    response_error = nil
    response = nil

    with_current_contact(attempt, delivery: true) do |contact|
      begin
        callback_url = SmsCallbackUrl.build(public_callback_url: @public_callback_url,
          correlation_token: prepared.callback_token)
        response = @gateway.send_delivery(phone_number: contact.phone_number, body:, callback_url:)
      rescue TwilioSmsGateway::Rejected => error
        response_error = error
        reject!(attempt)
      rescue TwilioSmsGateway::Uncertain => error
        response_error = error
        mark_uncertain!(attempt)
      rescue TwilioSmsGateway::InvalidRequest, TwilioSmsGateway::Disabled => error
        response_error = error
        reject!(attempt)
      rescue StandardError => error
        response_error = error
        mark_uncertain!(attempt)
      end
    end
    raise response_error if response_error

    update_provider_response!(attempt, response, verification: false)
  end

  private
    def prepare_attempt(actor:, contact:, budget_period:, idempotency_key:, max_cost_units:, operation:,
      request_digest:, require_delivery_consent:, callback_token:, related_attempt: nil,
      expected_contact_revision: nil)
      ensure_offline_test!
      raise IneligibleContact unless actor&.active? && actor.email_verified? && contact&.persisted? &&
        contact.user_id == actor.id

      digest = nil
      attempt = nil
      UserPhoneContact.transaction do
        current_user = User.lock.find(actor.id)
        current_contact = UserPhoneContact.lock.find(contact.id)
        validate_contact!(current_contact, current_user, require_delivery_consent:)
        raise IneligibleContact if expected_contact_revision &&
          current_contact.revision != expected_contact_revision
        digest = SmsSecurity.digest(key: @hmac_key, value: current_contact.phone_number)
        lock_verification_number!(digest) if operation == "verification_start"
        token_digest = callback_token && SmsSecurity.digest(key: @hmac_key, value: callback_token)
        existing = SmsAttempt.lock.find_by(idempotency_key:)
        if existing
          raise SmsBudgetLedger::IdempotencyConflict unless same_attempt?(existing, actor: current_user, current_contact:,
            operation:, request_digest:, budget_period:, max_cost_units:, related_attempt:)

          attempt = existing
          callback_token = nil
          next
        end

        if operation == "verification_start"
          validate_verification_request_limit!(user: current_user, phone_digest: digest)
        elsif operation == "verification_check"
          challenge = SmsAttempt.lock.find(related_attempt.id)
          validate_verification_challenge!(challenge, current_contact)
          raise SmsBudgetLedger::InvalidBudget unless challenge.sms_budget_reservation.sms_budget_period_id == budget_period.id
          checks = SmsAttempt.where(related_attempt: challenge, operation: "verification_check").count
          raise VerificationLimitExceeded if checks >= CommunicationLimits.phone_verification_max_attempts
        end

        reservation = if operation == "verification_check"
          challenge.sms_budget_reservation
        else
          SmsBudgetLedger.reserve!(period: budget_period, user: current_user,
            idempotency_key:, phone_digest: digest, amount_units: max_cost_units)
        end
        attempt = SmsAttempt.create!(
          user: current_user, user_phone_contact: current_contact, sms_budget_reservation: reservation,
          related_attempt:, operation:, status: "reserved", idempotency_key:,
          contact_revision: current_contact.revision, phone_digest: digest,
          request_digest:, callback_token_digest: token_digest
        )
      end
      PreparedAttempt.new(attempt:, callback_token:)
    end

    def claim!(prepared, claimed_by:)
      attempt = prepared.attempt
      raise InvalidRequest unless claimed_by.is_a?(String) &&
        claimed_by.match?(/\A[a-zA-Z0-9._:-]{1,100}\z/)
      raise DuplicateEmission unless prepared.callback_token || attempt.operation != "delivery"

      SmsAttempt.transaction do
        user = User.lock.find(attempt.user_id)
        contact = UserPhoneContact.lock.find(attempt.user_phone_contact_id)
        current = SmsAttempt.lock.find(attempt.id)
        raise DuplicateEmission unless current.status == "reserved"

        validate_contact!(contact, user, require_delivery_consent: current.operation == "delivery")
        raise IneligibleContact unless contact.revision == current.contact_revision &&
          SmsSecurity.digest(key: @hmac_key, value: contact.phone_number) == current.phone_digest

        if current.operation == "verification_start"
          lock_verification_number!(current.phone_digest)
          validate_verification_request_limit!(user:, phone_digest: current.phone_digest, excluding: current.id)
        end
        current.update!(status: "claimed", claimed_at: Time.current, claimed_by:)
        current
      end
    rescue IneligibleContact, VerificationLimitExceeded
      cancel_before_emission!(attempt)
      raise
    end

    def with_current_contact(attempt, delivery:, verification_start: nil)
      failure = false
      UserPhoneContact.transaction do
        user = User.lock.find(attempt.user_id)
        contact = UserPhoneContact.lock.find(attempt.user_phone_contact_id)
        current = SmsAttempt.find(attempt.id)
        valid = contact.user_id == current.user_id && contact.revision == current.contact_revision &&
          SmsSecurity.digest(key: @hmac_key, value: contact.phone_number) == current.phone_digest
        begin
          validate_contact!(contact, user, require_delivery_consent: delivery)
        rescue IneligibleContact
          valid = false
        end
        challenge = SmsAttempt.lock.find(verification_start.id) if verification_start
        if challenge
          begin
            validate_verification_challenge!(challenge, contact)
          rescue IneligibleContact
            valid = false
          end
        end
        if valid
          yield contact, challenge
        else
          current.update!(status: "cancelled")
          SmsBudgetLedger.release!(current.sms_budget_reservation) unless current.operation == "verification_check"
          failure = true
        end
      end
      raise IneligibleContact if failure
    end

    def update_provider_response!(attempt, response, verification:)
      raise Uncertain, "provider_response_missing" unless response

      contradiction = false
      SmsAttempt.transaction do
        current = SmsAttempt.lock.find(attempt.id)
        if current.provider_reference.present? && current.provider_reference != response.reference
          current.update!(status: "contradiction")
          SmsBudgetLedger.mark_uncertain!(current.sms_budget_reservation) if
            current.sms_budget_reservation.status == "reserved"
          contradiction = true
        elsif verification
          status = response.status.in?(%w[pending approved canceled failed]) ? response.status : "failed"
          current.update!(provider_reference: response.reference, provider_status: status,
            status:, emitted_at: Time.current,
            completed_at: (Time.current if response.status == "approved"))
          if current.operation != "verification_check" && response.status.in?(%w[pending approved])
            SmsBudgetLedger.commit!(current.sms_budget_reservation)
          end
        else
          update_delivery_status!(current, response)
        end
        current.reload
      end
      raise Contradiction if contradiction

      attempt.reload
    end

    def update_delivery_status!(attempt, response)
      if attempt.status == "contradiction"
        return
      end
      if attempt.provider_reference.present? && attempt.provider_reference != response.reference
        attempt.update!(status: "contradiction")
        return
      end

      current_rank = PROVIDER_RANK[attempt.provider_status]
      response_rank = PROVIDER_RANK[response.status]
      if current_rank && response_rank && response_rank < current_rank
        return
      end
      if attempt.status.in?(SmsAttempt::TERMINAL_STATUSES)
        attempt.update!(status: "contradiction") if attempt.provider_status != response.status
        return
      end
      attempt.update!(provider_reference: response.reference, provider_status: response.status,
        status: response.status, emitted_at: Time.current)
      SmsBudgetLedger.commit!(attempt.sms_budget_reservation) if response.status == "delivered" &&
        attempt.sms_budget_reservation.status.in?(%w[reserved uncertain])
    end

    def reject!(attempt)
      SmsAttempt.transaction do
        current = SmsAttempt.lock.find(attempt.id)
        if current.provider_reference.present? || current.status.in?(SmsAttempt::PROVIDER_STATUSES)
          current.update!(status: "contradiction")
          SmsBudgetLedger.mark_uncertain!(current.sms_budget_reservation) if
            current.sms_budget_reservation.status == "reserved"
        else
          current.update!(status: "rejected", completed_at: Time.current)
          SmsBudgetLedger.release!(current.sms_budget_reservation) unless current.operation == "verification_check"
        end
      end
    end

    def mark_uncertain!(attempt)
      SmsAttempt.transaction do
        current = SmsAttempt.lock.find(attempt.id)
        unless current.status == "delivered" || current.status == "contradiction"
          current.update!(status: "uncertain")
        end
        SmsBudgetLedger.mark_uncertain!(current.sms_budget_reservation) if current.operation != "verification_check" &&
          current.sms_budget_reservation.status == "reserved"
      end
    end

    def cancel_before_emission!(attempt)
      SmsAttempt.transaction do
        current = SmsAttempt.lock.find(attempt.id)
        next unless current.status == "reserved"

        current.update!(status: "cancelled")
        SmsBudgetLedger.release!(current.sms_budget_reservation) unless current.operation == "verification_check"
      end
    end

    def same_attempt?(attempt, actor:, current_contact:, operation:, request_digest:, budget_period:,
      max_cost_units:, related_attempt:)
      reservation = attempt.sms_budget_reservation
      attempt.user_id == actor.id && attempt.user_phone_contact_id == current_contact.id &&
        attempt.contact_revision == current_contact.revision && attempt.phone_digest ==
          SmsSecurity.digest(key: @hmac_key, value: current_contact.phone_number) &&
        attempt.operation == operation && attempt.request_digest == request_digest &&
        reservation.sms_budget_period_id == budget_period.id &&
        (operation == "verification_check" || reservation.amount_units == max_cost_units) &&
        attempt.related_attempt_id == related_attempt&.id
    end

    def validate_contact!(contact, actor, require_delivery_consent:)
      raise IneligibleContact unless actor.active? && actor.email_verified? && contact.user_id == actor.id &&
        contact.phone_number.match?(/\A\+[1-9][0-9]{7,14}\z/)
      return unless require_delivery_consent
      return if contact.verified_at.present? && contact.sms_consent_at.present? &&
        contact.sms_consent_revision == contact.revision

      raise IneligibleContact
    end

    def validate_body!(body)
      valid = body.is_a?(String) && body.present? && body.length <= 1_600
      raise InvalidRequest unless valid
    end

    def validate_verification_challenge!(challenge, contact)
      valid = challenge.operation == "verification_start" && challenge.status == "pending" &&
        challenge.user_id == contact.user_id && challenge.user_phone_contact_id == contact.id &&
        challenge.contact_revision == contact.revision && challenge.provider_reference.present? &&
        challenge.emitted_at.present? &&
        challenge.emitted_at > Time.current - CommunicationLimits.phone_verification_ttl_seconds.seconds
      raise IneligibleContact unless valid
    end

    def lock_verification_number!(phone_digest)
      key = [ phone_digest.first(16) ].pack("H*").unpack1("q>")
      bind = ActiveRecord::Relation::QueryAttribute.new("key", key, ActiveRecord::Type::Integer.new(limit: 8))
      SmsAttempt.connection.exec_query("SELECT pg_advisory_xact_lock($1::bigint)::text", "SMS verification lock", [ bind ])
    end

    def validate_verification_request_limit!(user:, phone_digest:, excluding: nil)
      requests = SmsAttempt.where(operation: "verification_start")
        .where("user_id = :user_id OR phone_digest = :phone_digest", user_id: user.id, phone_digest:)
      requests = requests.where.not(id: excluding) if excluding
      now = Time.current
      window_start = now - CommunicationLimits.phone_verification_window_seconds.seconds
      recent = requests.where("created_at > :since OR claimed_at > :since", since: window_start).count
      daily = requests.where("created_at > :since OR claimed_at > :since", since: now - 1.day).count
      raise VerificationLimitExceeded if recent >= CommunicationLimits.phone_verification_requests_per_window ||
        daily >= CommunicationLimits.phone_verification_requests_per_day
    end

    def ensure_offline_test!
      raise TwilioSmsGateway::Disabled, "sms_integration_not_authorized" unless Rails.env.test?
    end
end
