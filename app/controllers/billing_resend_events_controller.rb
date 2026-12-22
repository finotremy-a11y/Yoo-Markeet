class BillingResendEventsController < ApplicationController
  allow_unauthenticated_access
  skip_after_action :verify_authorized
  skip_forgery_protection

  def create
    BillingResendEvents.receive!(
      body: request.body.read(BillingResendEvents::MAX_BODY_BYTES + 1),
      event_id: request.headers["svix-id"],
      timestamp: request.headers["svix-timestamp"],
      signature: request.headers["svix-signature"],
      secret: ENV["BILLING_RESEND_WEBHOOK_SECRET"]
    )
    head :ok
  rescue BillingResendEvents::InvalidSignature
    head :forbidden
  rescue BillingResendEvents::InvalidEvent
    head :bad_request
  rescue BillingResendEvents::Conflict
    head :conflict
  rescue BillingResendEvents::ConfigurationError, BillingEmailLab::Unavailable
    head :service_unavailable
  end
end
