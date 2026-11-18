class ModerationReviewsController < ApplicationController
  around_action :without_tenant
  rate_limit to: 5, within: 3.minutes, only: :create, with: -> { head :too_many_requests }

  def index
    @pagy, @events = pagy(:offset, policy_scope(CommunicationModerationEvent).where(anonymized_at: nil).order(id: :desc))
    # Platform staff must use the separately audited moderation interface.
    raise Pundit::NotAuthorizedError if Current.user.platform_admin?

    response.headers["Cache-Control"] = "private, no-store"
  end

  def show
    @event = policy_scope(CommunicationModerationEvent).find(params[:id])
    authorize @event, :review?
    @review = ModerationReviewRequest.find_by(communication_moderation_event: @event, requested_by: Current.user)
    response.headers["Cache-Control"] = "private, no-store"
  end

  def create
    event = policy_scope(CommunicationModerationEvent).find(params[:communication_moderation_event_id])
    authorize event, :review?
    review = CommunicationModeration.review!(actor: Current.user, event:)
    redirect_to conversation_path(review.conversation)
  rescue CommunicationModeration::InvalidAction, ActiveRecord::RecordInvalid
    redirect_to moderation_review_path(event), alert: t("communication_moderation.invalid")
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
