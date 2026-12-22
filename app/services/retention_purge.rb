# Executes the active categories of config/retention.yml. Idempotent: a second run at the same time deletes nothing.
class RetentionPurge
  BATCH_SIZE = 500

  def self.call(at: Time.current)
    new(at).call
  end

  def initialize(at)
    @at = at
  end

  def call
    RetentionPolicy.active.each do |rule|
      purged, held = public_send(rule.category, rule.cutoff(@at))
      RetentionPurgeLog.create!(category: rule.category, ran_at: @at, purged_count: purged, held_count: held)
    end
  end

  def conversations(_cutoff)
    MessageRetention.call(at: @at)
  end

  def seller_application_rejected(cutoff)
    purge_applications(SellerApplication.where(status: "rejected")) do |application|
      decision = application.events.where(event_type: "rejected").maximum(:occurred_at)
      application.rejected? && decision && decision <= cutoff
    end
  end

  def seller_application_abandoned(cutoff)
    purge_applications(SellerApplication.where(status: %w[draft changes_requested])) do |application|
      versions = application.versions
      last_activity = [
        application.created_at, application.updated_at,
        application.events.maximum(:occurred_at),
        versions.maximum(:updated_at),
        SellerApplicationDocument.where(seller_application_version_id: versions.select(:id)).maximum(:updated_at)
      ].compact.max
      (application.draft? || application.changes_requested?) && last_activity <= cutoff
    end
  end

  def seller_application_accepted(cutoff)
    purged = 0
    held = 0
    SellerApplication.where(status: "accepted").joins(versions: :documents)
      .where(seller_application_documents: { scan_status: "clean" })
      .where.not(seller_application_documents: { replaces_document_id: nil }).distinct.find_each do |application|
      application.with_lock do
        next unless application.accepted?
        next if held?(application)

        SellerApplicationDocument.where(seller_application_version_id: application.versions.select(:id), scan_status: "clean")
          .where.not(replaces_document_id: nil).find_each do |replacement|
          original = replacement.replaces_document
          replacement.update!(replaces_document: nil)
          original.destroy!
          purged += 1
        end
      end
    end
    SellerApplication.where(status: "accepted").joins(:shop).where(shops: { closed_at: ..cutoff }).find_each do |application|
      application.with_lock do
        shop = application.shop
        next unless application.accepted? && shop&.closed_at && shop.closed_at <= cutoff

        if held?(application)
          held += 1
        else
          documents = SellerApplicationDocument.where(seller_application_version_id: application.versions.select(:id))
          documents.update_all(replaces_document_id: nil)
          documents.find_each do |document|
            document.destroy!
            purged += 1
          end
        end
      end
    end
    [ purged, held ]
  end

  def seller_scan_rejected_events(cutoff)
    purged = 0
    held = 0
    SellerApplicationEvent.where(event_type: "document_scan_rejected", occurred_at: ..cutoff).find_each do |event|
      application = SellerApplication.find_by(id: event.seller_application_id)
      next unless application

      application.with_lock do
        if held?(application)
          held += 1
        elsif SellerApplicationEvent.where(id: event.id, event_type: "document_scan_rejected", occurred_at: ..cutoff).delete_all == 1
          purged += 1
        end
      end
    end
    [ purged, held ]
  end

  def security_events(cutoff)
    delete_before(SecurityEvent, :occurred_at, cutoff)
  end

  def platform_admin_access_logs(cutoff)
    delete_before(PlatformAdminAccessLog, :created_at, cutoff)
  end

  def platform_export_authorizations(cutoff)
    purged = 0
    held = 0
    ActsAsTenant.without_tenant do
      PlatformExportAuthorization.where.not(closed_at: nil).where(closed_at: ..cutoff).find_each do |authorization|
        PlatformExportAuthorization.transaction(requires_new: true) do
          authorization.lock!
          next unless authorization.closed_at && authorization.closed_at <= cutoff

          if held?(authorization)
            held += 1
            next
          end

          PlatformExportAuthorizationEvent.where(
            platform_export_authorization_id: authorization.id, shop_id: authorization.shop_id
          ).delete_all
          PlatformExportAttempt.where(
            platform_export_authorization_id: authorization.id, shop_id: authorization.shop_id
          ).delete_all
          PlatformExportAuthorizationItem.where(
            platform_export_authorization_id: authorization.id, shop_id: authorization.shop_id
          ).delete_all
          RetentionHold.where(record_type: "PlatformExportAuthorization", record_id: authorization.id).delete_all
          authorization.destroy!
          purged += 1
        end
      end
    end
    [ purged, held ]
  end

  def account_assistance_requests(cutoff)
    delete_before(AccountAssistanceRequest, :closed_at, cutoff)
  end

  def retention_purge_logs(cutoff)
    delete_before(RetentionPurgeLog, :ran_at, cutoff)
  end

  def group_invitations(cutoff)
    purged = 0
    ActsAsTenant.without_tenant do
      GroupInvitation.where(expires_at: ..cutoff).find_each(batch_size: BATCH_SIZE) do |invitation|
        invitation.with_lock do
          next unless invitation.expires_at <= cutoff

          invitation.delete
          purged += 1
        end
      end
    end
    [ purged, 0 ]
  end

  # Deletes every collaborator invitation 30 days after expiry. A never-used invitation leaves an
  # invitation_expired event dated at its expiry, carrying only its random reference.
  def shop_staff_invitations(cutoff)
    purged = 0
    ActsAsTenant.without_tenant do
      ShopStaffInvitation.where(expires_at: ..cutoff).find_each(batch_size: BATCH_SIZE) do |invitation|
        invitation.with_lock do
          next unless invitation.expires_at <= cutoff

          if invitation.pending?
            ShopStaffEvent.create!(shop_id: invitation.shop_id, action: "invitation_expired",
              invitation_reference: invitation.invitation_reference, occurred_at: invitation.expires_at)
          end
          invitation.delete
          purged += 1
        end
      end
    end
    [ purged, 0 ]
  end

  # Append-only journal: rows are deleted in SQL, never edited (matrix line 11 lists no exception).
  def collaborator_permission_history(cutoff)
    purged = 0
    ActsAsTenant.without_tenant do
      ShopStaffEvent.where(occurred_at: ..cutoff).in_batches(of: BATCH_SIZE) { |batch| purged += batch.delete_all }
    end
    [ purged, 0 ]
  end

  def product_reports(cutoff)
    existing = ActsAsTenant.without_tenant { delete_before(ProductReport, :closed_at, cutoff) }
    existing.zip(CommunicationModerationRetention.reports(cutoff)).map(&:sum)
  end

  def product_moderation_reviews(cutoff)
    purged, held = CommunicationModerationRetention.reviews(cutoff)
    ActsAsTenant.without_tenant do
      ProductModerationReview.where(closed_at: ..cutoff).find_each do |review|
        review.product.with_lock do
          review.lock!
          next unless review.closed_at && review.closed_at <= cutoff && (review.decided? || review.superseded?)

          resolution = ProductModerationResolution.find_by(product_moderation_review_id: review.id)
          if held?(review) || held?(review.product_moderation_event) || (resolution && held?(resolution))
            held += 1
            next
          end
          ProductModerationResolution.where(product_moderation_review_id: review.id).update_all(product_moderation_review_id: nil)
          ProductReviewAttachment.where(product_moderation_review_id: review.id).find_each do |attachment|
            blob = attachment.blob
            attachment.destroy!
            blob&.purge
          end
          ProductModerationReviewEvent.where(product_moderation_review_id: review.id).delete_all
          RetentionHold.where(record_type: "ProductModerationReview", record_id: review.id).delete_all
          review.destroy!
          purged += 1
        end
      end
    end
    [ purged, held ]
  end

  def moderation_decisions(cutoff)
    purged, held = CommunicationModerationRetention.decisions(cutoff)
    ActsAsTenant.without_tenant do
      ProductModerationResolution.where(decided_at: ..cutoff).find_each do |resolution|
        resolution.product.with_lock do
          resolution.lock!
          next unless resolution.decided_at <= cutoff
          next if resolution.product_moderation_review_id.present?

          if held?(resolution) || held?(resolution.product_moderation_event)
            held += 1
            next
          end
          AnonymizedModerationDecision.create!(category: resolution.category, decision: resolution.outcome,
            occurred_year: resolution.decided_at.year)
          RetentionHold.where(record_type: "ProductModerationResolution", record_id: resolution.id).delete_all
          resolution.destroy!
          purged += 1
        end
      end
      ProductModerationEvent.where(closed_at: ..cutoff).find_each do |event|
        event.product.with_lock do
          event.lock!
          next unless event.closed_at && event.closed_at <= cutoff
          next if ProductModerationReview.exists?(product_moderation_event_id: event.id)
          next if ProductModerationResolution.exists?(product_moderation_event_id: event.id)

          if held?(event)
            held += 1
            next
          end
          AnonymizedModerationDecision.create!(category: event.category, decision: event.measure,
            occurred_year: event.created_at.year)
          RetentionHold.where(record_type: "ProductModerationEvent", record_id: event.id).delete_all
          event.destroy!
          purged += 1
        end
      end
    end
    [ purged, held ]
  end

  def orders(_cutoff)
    purged = 0
    held = 0
    @synthetic_b2b_retention = BillingB2bSyntheticIssuance.retention_active!
    months = RetentionPolicy.for("orders").duration_months
    ActsAsTenant.without_tenant do
      Order.where(status: Order::TERMINAL_STATUSES, anonymized_at: nil)
        .joins(:order_events).where(order_events: { action: %w[deliver accept_cancellation refuse], created_at: ..(@at - (months - 1).months) })
        .distinct.find_each(batch_size: BATCH_SIZE) do |candidate|
        actor_ids = OrderEvent.where(order_id: candidate.id, shop_id: candidate.shop_id,
          action: %w[mark_paid correct_payment]).where.not(actor_id: nil).distinct.pluck(:actor_id)
        Order.transaction(requires_new: true) do
          User.where(id: actor_ids).order(:id).lock("FOR NO KEY UPDATE").load
          Shop.lock.find(candidate.shop_id)
          order = Order.lock.find(candidate.id)
          next if order.anonymized_at? || !Order::TERMINAL_STATUSES.include?(order.status)

          action = { "delivered" => "deliver", "cancelled" => "accept_cancellation", "refused" => "refuse" }.fetch(order.status)
          finished_at = order.order_events.where(action: action, to_status: order.status).maximum(:created_at)
          next unless finished_at && finished_at + months.months <= @at

          if held?(order)
            held += 1
            next
          end
          anonymize_order(order)
          purged += 1
        end
      end
    end
    [ purged, held ]
  end

  def order_payment_records(_cutoff)
    purged = 0
    held = 0
    months = RetentionPolicy.for("order_payment_records").duration_months
    ActsAsTenant.without_tenant do
      OrderPaymentRecord.joins(:order).where.not(orders: { anonymized_at: nil })
        .where(occurred_at: ..(@at - (months - 1).months)).find_each(batch_size: BATCH_SIZE) do |candidate|
        Order.transaction(requires_new: true) do
          order = Order.lock.find_by(id: candidate.order_id, shop_id: candidate.shop_id)
          next unless order&.anonymized_at?

          record = OrderPaymentRecord.lock.find_by(id: candidate.id, order_id: order.id, shop_id: order.shop_id)
          next unless record && record.occurred_at + months.months <= @at

          if held?(order)
            held += 1
          else
            OrderPaymentRecord.where(id: record.id, shop_id: order.shop_id).delete_all
            purged += 1
          end
        end
      end
    end
    [ purged, held ]
  end

  private
    def anonymize_order(order)
      PlatformExportAuthorizationItem.detach_source!(
        source_type: "order", source_id: order.id, shop_id: order.shop_id,
        at: @at, reason: "Order source anonymized"
      )
      GroupDeliveryResponse.where(shop_id: order.shop_id, order_id: order.id).update_all(order_id: nil, buyer_id: nil)
      order.order_events.where(action: %w[mark_paid correct_payment]).find_each do |event|
        OrderPaymentRecord.capture!(event)
      end
      if order.delivered?
        slot = FulfillmentSlot.lock.find_by!(id: order.fulfillment_slot_id, shop_id: order.shop_id)
        slot.update!(anonymized_occupancy_count: slot.anonymized_occupancy_count + 1)
      end

      reservation_ids = order.order_items.where.not(stock_reservation_id: nil).select(:stock_reservation_id)
      StockMovement.where(shop_id: order.shop_id, stock_reservation_id: reservation_ids).update_all(actor_id: nil)
      StockReservation.where(shop_id: order.shop_id, id: reservation_ids).update_all(actor_id: nil)
      OrderCancellationRequest.where(shop_id: order.shop_id, order_id: order.id).update_all(requested_by_id: nil)
      order.order_fulfillment_proposals.find_each do |proposal|
        redacted = lambda do |terms|
          terms.slice("slot").merge("point" => terms.fetch("point").slice("mode").merge("name" => nil, "location" => nil))
        end
        OrderFulfillmentProposal.where(id: proposal.id, shop_id: order.shop_id).update_all(
          source_slot_id: nil, target_slot_id: nil, reason: nil,
          original_fulfillment: redacted.call(proposal.original_fulfillment),
          proposed_fulfillment: redacted.call(proposal.proposed_fulfillment)
        )
      end
      notifications = OrderNotification.where(shop_id: order.shop_id, order_id: order.id)
      notifications.where(email_delivered_at: nil, email_suppressed_at: nil).update_all(email_suppressed_at: @at, next_email_attempt_at: nil)
      notifications.update_all(recipient_id: nil)
      order.delivery_note&.then do |note|
        PlatformExportAuthorizationItem.detach_source!(
          source_type: "delivery_note", source_id: note.id, shop_id: note.shop_id,
          at: @at, reason: "Delivery note source anonymized"
        )
        retained = @synthetic_b2b_retention && BillingB2bSyntheticRetention.detach_source!(order:, note:, at: @at)
        unless retained
          snapshot = note.snapshot.slice("items", "subtotal_cents", "fee_cents", "total_cents")
          DeliveryNote.where(id: note.id, shop_id: order.shop_id).update_all(
            snapshot: snapshot, professional_customer_id: nil, anonymized_at: @at)
        end
        detached_source_ids = @synthetic_b2b_retention ?
          BillingB2bSyntheticRetention.detached_note_ids(shop_id: order.shop_id) : []
        InvoiceDraftVersion.redact_source!(note: note, at: @at, detached_source_ids:)
      end
      RetentionHold.where(record_type: "Order", record_id: order.id).where.not(released_at: nil)
        .update_all(placed_by_id: nil, reason: RetentionHold::REDACTED_REASON)
      order.order_events.find_each do |event|
        operation = event.operation.slice("action", "from_payment_status", "to_payment_status", "order_item_id", "new_unit_price_cents", "price_proposal_id")
        OrderEvent.where(id: event.id, shop_id: order.shop_id, order_id: order.id).update_all(
          actor_id: nil, session_id: nil, reason: nil, idempotency_key: nil,
          operation: operation, notification_recorded_at: event.notification_recorded_at || @at
        )
      end
      summary = order.summary.slice("shop_id", "slot", "items", "subtotal_cents", "fee_cents", "total_cents")
      summary["point"] = order.summary.fetch("point").slice("mode").merge("name" => nil, "location" => nil)
      fulfillment = order.confirmed_fulfillment&.slice("slot")
      fulfillment["point"] = order.confirmed_fulfillment.fetch("point").slice("mode").merge("name" => nil, "location" => nil) if fulfillment
      Order.where(id: order.id, shop_id: order.shop_id).update_all(
        user_id: nil, fulfillment_slot_id: nil, professional_customer_id: nil, submission_key: nil, summary_digest: nil,
        group_id: nil, weekly_offer_id: nil, group_delivery_id: nil, group_delivery_version_id: nil,
        summary: summary, confirmed_fulfillment: fulfillment, anonymized_at: @at
      )
    end

    def delete_before(model, column, cutoff)
      purged = 0
      held = 0
      model.where(column => ..cutoff).find_each do |record|
        record.with_lock do
          next unless record.public_send(column) && record.public_send(column) <= cutoff
          next if record.is_a?(AccountAssistanceRequest) && record.status != "closed"

          if held?(record)
            held += 1
          else
            RetentionHold.where(record_type: model.name, record_id: record.id).delete_all
            record.destroy!
            purged += 1
          end
        end
      end
      [ purged, held ]
    end

    def held?(record)
      RetentionHold.active.exists?(record_type: record.class.name, record_id: record.id)
    end

    def purge_applications(scope)
      purged = 0
      held = 0
      scope.find_each(batch_size: BATCH_SIZE) do |application|
        application.with_lock do
          next unless yield(application)

          if held?(application)
            held += 1
          else
            purge_application(application)
            purged += 1
          end
        end
      end
      [ purged, held ]
    end

    def purge_application(application)
      versions = SellerApplicationVersion.where(seller_application_id: application.id)
      documents = SellerApplicationDocument.where(seller_application_version_id: versions.select(:id))
      documents.update_all(replaces_document_id: nil)
      documents.find_each do |document|
        document.destroy!
      end
      SellerApplicationEvent.where(seller_application_id: application.id).delete_all
      versions.delete_all
      RetentionHold.where(record_type: "SellerApplication", record_id: application.id).delete_all
      application.delete
    end
end
