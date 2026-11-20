class SmsBudgetLedger
  class LimitExceeded < StandardError; end
  class IdempotencyConflict < StandardError; end
  class InvalidBudget < StandardError; end

  def self.reserve!(period:, user:, idempotency_key:, phone_digest:, amount_units:)
    validate_reservation!(period:, user:, idempotency_key:, phone_digest:, amount_units:)

    SmsBudgetPeriod.transaction do
      existing = SmsBudgetReservation.lock.find_by(idempotency_key:)
      next existing if existing && same_reservation?(existing, period:, user:, phone_digest:, amount_units:)
      raise IdempotencyConflict if existing

      period.lock!
      raise InvalidBudget if period.mode == "test" && !Rails.env.test?
      raise InvalidBudget unless period.starts_at <= Time.current && Time.current < period.ends_at

      buckets = lock_buckets(period:, user:, phone_digest:)
      raise LimitExceeded if buckets.any? do |bucket|
        bucket.reserved_units + bucket.committed_units + amount_units > bucket.limit_units
      end

      reservation = SmsBudgetReservation.create!(
        sms_budget_period: period, user:, idempotency_key:, phone_digest:, amount_units:, status: "reserved"
      )
      buckets.each { |bucket| bucket.update!(reserved_units: bucket.reserved_units + amount_units) }
      reservation
    end
  rescue ActiveRecord::RecordNotUnique
    existing = SmsBudgetReservation.find_by(idempotency_key:)
    return existing if existing && same_reservation?(existing, period:, user:, phone_digest:, amount_units:)

    raise IdempotencyConflict
  end

  def self.commit!(reservation)
    # Commit the full reserved maximum, not a provider invoice or an estimate of actual spend.
    transition!(reservation, to: "committed", allow_uncertain: true)
  end

  def self.mark_uncertain!(reservation)
    SmsBudgetPeriod.transaction do
      period = SmsBudgetPeriod.lock.find(reservation.sms_budget_period_id)
      current = SmsBudgetReservation.lock.find(reservation.id)
      next current if current.status == "uncertain"
      raise InvalidBudget unless current.status == "reserved"

      current.update!(status: "uncertain")
    end
  end

  def self.release!(reservation, attested: false)
    SmsBudgetPeriod.transaction do
      period = SmsBudgetPeriod.lock.find(reservation.sms_budget_period_id)
      current = SmsBudgetReservation.lock.find(reservation.id)
      next current if current.status == "released"
      raise InvalidBudget unless current.status == "reserved" || current.status == "uncertain" && attested

      buckets = lock_buckets(period:, user: current.user, phone_digest: current.phone_digest)
      buckets.each { |bucket| bucket.update!(reserved_units: bucket.reserved_units - current.amount_units) }
      current.update!(status: "released")
    end
  end

  def self.lock_buckets(period:, user:, phone_digest:)
    scopes = [
      [ "global", "global", period.global_limit_units ],
      [ "number", phone_digest, period.number_limit_units ],
      [ "user", user.id.to_s, period.user_limit_units ]
    ].sort_by { |kind, key, _| [ kind, key ] }

    scopes.map do |kind, key, limit|
      bucket = SmsBudgetBucket.find_or_create_by!(
        sms_budget_period: period, scope_kind: kind, scope_key: key
      ) { |new_bucket| new_bucket.limit_units = limit }
      bucket.lock!
    end
  end
  private_class_method :lock_buckets

  def self.transition!(reservation, to:, allow_uncertain:)
    SmsBudgetPeriod.transaction do
      period = SmsBudgetPeriod.lock.find(reservation.sms_budget_period_id)
      current = SmsBudgetReservation.lock.find(reservation.id)
      next current if current.status == to
      allowed = current.status == "reserved" || allow_uncertain && current.status == "uncertain"
      raise InvalidBudget unless allowed

      buckets = lock_buckets(period:, user: current.user, phone_digest: current.phone_digest)
      buckets.each do |bucket|
        bucket.update!(
          reserved_units: bucket.reserved_units - current.amount_units,
          committed_units: bucket.committed_units + current.amount_units
        )
      end
      current.update!(status: to)
    end
  end
  private_class_method :transition!

  def self.validate_reservation!(period:, user:, idempotency_key:, phone_digest:, amount_units:)
    valid = period.is_a?(SmsBudgetPeriod) && user.is_a?(User) &&
      idempotency_key.is_a?(String) && idempotency_key.present? && idempotency_key.length <= 128 &&
      phone_digest.is_a?(String) && phone_digest.match?(/\A[0-9a-f]{64}\z/) &&
      amount_units.is_a?(Integer) && amount_units.positive?
    raise InvalidBudget unless valid
  end
  private_class_method :validate_reservation!

  def self.same_reservation?(reservation, period:, user:, phone_digest:, amount_units:)
    reservation.sms_budget_period_id == period.id && reservation.user_id == user.id &&
      reservation.phone_digest == phone_digest && reservation.amount_units == amount_units
  end
  private_class_method :same_reservation?
end
