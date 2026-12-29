class BillingResendDeliveryJob < ApplicationJob
  queue_as :billing_mail

  class Blocked < StandardError; end
  class EligibilityBlocked < Blocked; end
  class Uncertain < StandardError; end

  def perform(shop_id, delivery_id, authorization_id = nil)
    BillingEmailLab.send(:require_lab!)
    raise BillingEmailLab::AmbientTransaction if ActiveRecord::Base.connection.transaction_open?
    shop = Shop.find(shop_id)
    ActsAsTenant.with_tenant(shop) do
      return unless reserve_start!(shop, delivery_id, authorization_id)

      attempt = claim(shop, delivery_id, authorization_id)
      raise EligibilityBlocked, "Eligibility review required" if attempt == :eligibility_blocked
      return unless attempt

      deliver(shop, delivery_id, attempt, authorization_id)
    end
  end

  private
    def reserve_start!(shop, delivery_id, authorization_id)
      reservations = BillingEmailEnqueueReservation.where(shop_id: shop.id, billing_email_delivery_id: delivery_id,
        billing_execution_authorization_id: authorization_id, job_uuid: job_id)
      return true if reservations.where(started_at: nil).where.not(enqueue_reserved_at: nil).update_all(started_at: Time.current) == 1

      raise BillingEmailLab::Invalid unless reservations.where.not(started_at: nil).exists?

      Rails.logger.warn("billing_email_duplicate_job shop_id=#{shop.id} delivery_id=#{delivery_id} job_id=#{job_id}")
      false
    end

    def claim(shop, delivery_id, authorization_id)
      BillingEmailDelivery.transaction do
        shop.lock!
        request = BillingEmailDelivery.lock.find(delivery_id)
        next unless request.status == "pending" && request.correlation_id.present?
        raise BillingEmailLab::Invalid if request.resend_email_id.present? || request.billing_email_delivery_events.exists?
        if BillingIncident.exists?(billing_email_delivery_id: request.id, kind: "eligibility_expired")
          next unless request.attempted_at.nil?

          request.update!(status: "blocked", last_error_code: BillingEmailDelivery::ELIGIBILITY_REVIEW_BLOCKED)
          next :eligibility_blocked
        end
        next if BillingIncident.where(billing_email_delivery_id: request.id,
          kind: %w[job_failed delivery_uncertain]).exists?

        BillingExecutionWorkflow.verify!(request:, authorization_id:)
        raise BillingEmailLab::Invalid unless BillingLocalSimulation.exists?(billing_email_delivery: request,
          billing_execution_authorization_id: authorization_id, billing_document_id: request.billing_document_id)

        request.update!(status: "simulating", attempted_at: Time.current)
        [ request.actor_id, request.request_session_id, request.shop_context_version ]
      end
    end

    def deliver(shop, delivery_id, attempt, authorization_id)
      actor_id, session_id, context_version = attempt
      transport_started = false
      session = Session.find_by(id: session_id, user_id: actor_id)
      raise Blocked, "Session unavailable" unless session

      actor = User.find(actor_id)
      outcome = Current.set(session:, shop_context_snapshot: [ session_id, shop.id, context_version ]) do
        InvoiceDraftWorkflow.send(:with_seller, actor) do |user, locked_shop|
          BillingEmailLab.send(:require_lab!)
          BillingWorkflow.send(:require_locked_session!)
          request = BillingEmailDelivery.lock.find(delivery_id)
          raise Blocked, "Request changed" unless request.status == "simulating" && request.actor_id == user.id &&
            request.request_session_id == session.id && request.shop_context_version == context_version &&
            request.resend_email_id.nil? && !request.billing_email_delivery_events.exists?
          raise Blocked, "Incident requires review" if BillingIncident.where(
            billing_email_delivery_id: request.id, kind: %w[eligibility_expired job_failed delivery_uncertain]).exists?

          BillingExecutionWorkflow.verify!(request:, authorization_id:)
          raise Blocked, "Simulation authorization missing" unless BillingLocalSimulation.exists?(billing_email_delivery: request,
            billing_execution_authorization_id: authorization_id, billing_document_id: request.billing_document_id)

          evaluation = BillingEmailChannelEligibility.evaluate!(delivery: request, stage: "pre_transport",
            actor: user, shop: locked_shop)
          unless evaluation.decision == "allowed"
            request.update!(status: "blocked", last_error_code: "channel:#{evaluation.reason_code}")
            next :blocked
          end

          file, = BillingEmailLab.send(:revalidate!, request:, user:, shop: locked_shop, file_kind: "synthetic_original_pdf")
          bytes = file.verified_bytes!
          transport_started = true
          BillingLocalSimulationTransport.perform!(bytes:)
          request.update!(status: "simulated_accepted")
          :completed
        end
      end
      raise Blocked, "Email channel blocked before transport" if outcome == :blocked
    rescue Blocked, Pundit::NotAuthorizedError, ShopSelection::StaleContext, ActiveRecord::RecordNotFound,
        BillingEmailLab::Invalid, BillingPgFileLab::IntegrityError => error
      unless transport_started
        BillingEmailDelivery.transaction do
          request = BillingEmailDelivery.lock.find(delivery_id)
          request.update!(status: "blocked", last_error_code: "revalidation:#{error.class.name}".first(100)) if request.status == "simulating"
        end
      end
      raise Uncertain, "Simulated delivery outcome requires reconciliation", cause: error if transport_started

      raise Blocked, "Simulated delivery blocked", cause: error
    end
end
