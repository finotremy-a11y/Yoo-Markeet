class BillingDeliveryObserver
  def self.observe!(delivery:, kind:, source_key:)
    raise ArgumentError unless %w[job_failed delivery_uncertain].include?(kind)
    raise SecurityError unless ActsAsTenant.current_tenant&.id == delivery.shop_id

    delivery.shop.with_lock do
      observation = BillingDeliveryObservation.create_or_find_by!(shop: delivery.shop,
        billing_email_delivery: delivery, kind:, source_key:)
      last_resolution = BillingDeliveryReconciliation.joins(:billing_incident)
        .where(billing_email_delivery: delivery, outcome: %w[accepted not_sent], billing_incidents: { kind: })
        .order(decided_at: :desc, id: :desc).first
      if last_resolution.nil? || observation.id > last_resolution.observation_watermark
        BillingIncident.record_delivery!(kind:, delivery:)
      end
      observation
    end
  end
end
