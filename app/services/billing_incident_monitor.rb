class BillingIncidentMonitor
  Unavailable = BillingIncident::Unavailable

  def self.scan!
    require_enabled!
    invalid_shops = []
    Shop.find_each do |shop|
      begin
        ActsAsTenant.with_tenant(shop) { shop.with_lock { scan_shop!(shop) } }
      rescue BillingEmailLab::Invalid => error
        Rails.logger.error("billing_incident_invalid_review shop_id=#{shop.id} error=#{error.class}")
        invalid_shops << shop.id
      end
    end
    scan_failed_jobs!
    raise BillingEmailLab::Invalid, "Invalid eligibility reviews in shops: #{invalid_shops.join(', ')}" if invalid_shops.any?
  end

  def self.project_owner!(shop:)
    require_enabled!
    ActsAsTenant.with_tenant(shop) do
      shop.with_lock { BillingIncident.open.includes(:shop).find_each(&:notify_owner!) }
    end
  end

  def self.scan_suspected!(before:)
    require_enabled!
    raise ArgumentError, "A past cutoff is required" unless before.respond_to?(:acts_like?) &&
      before.acts_like?(:time) && before <= Time.current

    Shop.find_each do |shop|
      ActsAsTenant.with_tenant(shop) do
        shop.with_lock do
          BillingEmailDelivery.where(status: "simulating")
            .where("COALESCE(attempted_at, created_at) <= ?", before).find_each do |delivery|
            BillingDeliveryObserver.observe!(kind: "delivery_uncertain", delivery:,
              source_key: "stale_attempt:#{delivery.id}:#{delivery.attempted_at&.iso8601(6)}")
          end
          BillingEmailEnqueueReservation.joins(:billing_email_delivery)
            .where(billing_email_deliveries: { status: "pending" })
            .where("billing_email_enqueue_reservations.enqueue_reserved_at <= ?", before)
            .includes(:billing_email_delivery).find_each do |reservation|
            BillingDeliveryObserver.observe!(kind: "delivery_uncertain", delivery: reservation.billing_email_delivery,
              source_key: "stale_enqueue:#{reservation.id}")
          end
          BillingEmailDelivery.where(status: "pending")
            .where("billing_email_deliveries.created_at <= ?", before)
            .where.not(id: BillingEmailEnqueueReservation.select(:billing_email_delivery_id)).find_each do |delivery|
            BillingDeliveryObserver.observe!(kind: "delivery_uncertain", delivery:,
              source_key: "missing_reservation:#{delivery.id}")
          end
        end
      end
    end
  end

  def self.require_enabled!
    BillingIncident.require_enabled!
  end
  private_class_method :require_enabled!

  def self.scan_shop!(shop)
    today = Time.current.in_time_zone("Paris").to_date
    BillingEmailDelivery.where(status: "pending").find_each do |delivery|
      review_on = review_date!(delivery)
      BillingIncident.record_delivery!(kind: "eligibility_expired", delivery:) if review_on <= today
    end
    BillingEmailDelivery.where(status: "simulated_unknown").find_each do |delivery|
      BillingDeliveryObserver.observe!(kind: "delivery_uncertain", delivery:, source_key: "unknown:#{delivery.attempted_at&.iso8601(6)}")
    end
    BillingEmailDelivery.where(status: "blocked").find_each do |delivery|
      next if delivery.eligibility_review_blocked_before_attempt?

      BillingDeliveryObserver.observe!(kind: "job_failed", delivery:, source_key: "blocked:#{delivery.attempted_at&.iso8601(6)}")
    end
    scan_accounting!(shop)
    project_owner!(shop:)
  end
  private_class_method :scan_shop!

  def self.review_date!(delivery)
    value = delivery.eligibility.fetch("review_on")
    raise BillingEmailLab::Invalid unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)

    Date.iso8601(value)
  rescue KeyError, Date::Error
    raise BillingEmailLab::Invalid
  end
  private_class_method :review_date!

  def self.scan_accounting!(shop)
    documents = BillingDocument.select(:billing_issuer_id, :issued_on).distinct.to_a
    periods = ActsAsTenant.without_tenant do
      issuer_ids = documents.map(&:billing_issuer_id).uniq
      # The issuer FK prevents concurrent period inserts; row locks protect existing periods.
      BillingIssuer.where(id: issuer_ids).order(:id).lock.load
      BillingAccountingPeriod.where(billing_issuer_id: issuer_ids)
        .select(:billing_issuer_id, :starts_on, :closed_on).order(:id).lock("FOR SHARE").to_a.group_by(&:billing_issuer_id)
    end
    documents.group_by(&:billing_issuer_id).each do |issuer_id, issued|
      unresolved = issued.any? do |document|
        result = BillingAccountingPeriodStatus.for_periods(issued_on: document.issued_on, periods: periods.fetch(issuer_id, []))
        result.status != :known
      end
      if unresolved
        BillingIncident.record_issuer!(shop:, issuer_id:)
      else
        BillingIncident.open.where(kind: "accounting_closure_unknown", billing_issuer_id: issuer_id).find_each do |incident|
          incident.with_lock do
            unless incident.resolved_at?
              incident.update!(resolved_at: Time.current, resolution_reason: "accounting_status_known")
            end
          end
        end
      end
    end
  end
  private_class_method :scan_accounting!

  def self.scan_failed_jobs!
    SolidQueue::FailedExecution.joins(:job)
      .where(solid_queue_jobs: { class_name: "BillingResendDeliveryJob" }).includes(:job).find_each do |failure|
      arguments = failure.job.arguments
      values = arguments.is_a?(Hash) && arguments["arguments"]
      unless values.is_a?(Array) && [ 2, 3 ].include?(values.size) &&
          values.all? { |value| value.is_a?(Integer) && value.positive? }
        Rails.logger.warn("billing_incident_unattributed_failed_job job_id=#{failure.job_id}")
        next
      end

      shop = Shop.find_by(id: values.first)
      unless shop
        Rails.logger.warn("billing_incident_unattributed_failed_job job_id=#{failure.job_id}")
        next
      end
      ActsAsTenant.with_tenant(shop) do
        delivery = BillingEmailDelivery.find_by(id: values[1])
        unless delivery
          Rails.logger.warn("billing_incident_unattributed_failed_job job_id=#{failure.job_id}")
          next
        end
        shop.with_lock do
          delivery.reload
          if failure.error.is_a?(Hash) &&
              failure.error.with_indifferent_access[:exception_class] == BillingResendDeliveryJob::EligibilityBlocked.name &&
              delivery.eligibility_review_blocked_before_attempt?
            next
          end

          BillingDeliveryObserver.observe!(kind: "job_failed", delivery:, source_key: "queue:#{failure.id}:#{failure.job_id}")
          if delivery.status == "simulating"
            BillingDeliveryObserver.observe!(kind: "delivery_uncertain", delivery:, source_key: "queue:#{failure.id}:#{failure.job_id}")
          end
        end
      end
    end
  end
  private_class_method :scan_failed_jobs!
end
