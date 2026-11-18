module Admin
  class CommunicationModerationEventsController < ApplicationController
    include ModerationAccess
    around_action :without_tenant

    def index
      authorize CommunicationModerationEvent, :create?
      events = policy_scope(CommunicationModerationEvent).where(anonymized_at: nil).order(id: :desc)
      @pagy, @events = pagy(:offset, moderation_access_reason ? events : events.none)
      @events.each { |event| audit!(event) }
      response.headers["Cache-Control"] = "private, no-store"
    end

    def access
      authorize CommunicationModerationEvent, :create?
      redirect_to admin_communication_moderation_events_path,
        alert: (t("communication_moderation.reason_required") unless grant_moderation_access)
    end

    def show
      @event = policy_scope(CommunicationModerationEvent).find(params[:id])
      authorize @event, :show?
      audit!(@event)
      @reviews_pagy, @reviews = pagy(:offset,
        ModerationReviewRequest.where(communication_moderation_event: @event).includes(:conversation).order(:id), page_key: "reviews_page")
      @reviews.each { |review| audit!(review) }
      @notices_pagy, @notices = pagy(:offset, ModerationNotice.where(communication_moderation_event: @event).order(:id),
        page_key: "notices_page")
      @notices.each { |notice| audit!(notice) }
      response.headers["Cache-Control"] = "private, no-store"
    end

    def create
      authorize CommunicationModerationEvent, :create?
      raise Pundit::NotAuthorizedError unless moderation_access_reason

      target = case params[:target_type]
      when "account" then moderation_target_scope(User).find(params[:target_id])
      when "group" then moderation_target_scope(Group).find(params[:target_id])
      when "message" then moderation_target_scope(Message).find(params[:target_id])
      else raise Pundit::NotAuthorizedError
      end
      audit!(target)
      event = CommunicationModeration.decide!(actor: Current.user, target:, action: params[:moderation_action],
        reason: params[:reason], access_reason: moderation_access_reason)
      redirect_to admin_communication_moderation_event_path(event), notice: t("communication_moderation.updated")
    rescue CommunicationModeration::InvalidAction, ActiveRecord::RecordInvalid
      redirect_to admin_communication_moderation_events_path, alert: t("communication_moderation.invalid")
    end

    def update
      event = policy_scope(CommunicationModerationEvent).find(params[:id])
      authorize event, :create?
      audit!(event)
      review = ModerationReviewRequest.where(communication_moderation_event: event).find(params[:review_id])
      audit!(review)
      CommunicationModeration.close_review!(actor: Current.user, review:, outcome: params[:outcome],
        reason: params[:reason], access_reason: moderation_access_reason)
      redirect_to admin_communication_moderation_event_path(event), notice: t("communication_moderation.updated")
    rescue CommunicationModeration::InvalidAction, ActiveRecord::RecordInvalid
      redirect_to admin_communication_moderation_event_path(event), alert: t("communication_moderation.invalid")
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end

      def audit!(record)
        RetentionHold.authorize!(Current.user)
        log_moderation_access!(record)
      rescue SecurityError
        raise Pundit::NotAuthorizedError
      end

      def moderation_target_scope(model)
        raise Pundit::NotAuthorizedError unless moderation_access_reason

        policy_scope(model, policy_scope_class: CommunicationModerationTargetPolicy::Scope)
      end
  end
end
