module Admin
  class ProductCategoryEventsController < ApplicationController
    before_action :no_store

    def index
      authorize ProductCategoryEvent, :index?
      events = policy_scope(ProductCategoryEvent).includes(:actor, :product_category).order(created_at: :desc, id: :desc)
      return unless access_reason

      ProductCategoryEvent.transaction do
        raise Pundit::NotAuthorizedError unless ProductCategoryManagement.enabled?

        begin
          RetentionHold.authorize!(Current.user, lock: true)
        rescue SecurityError
          raise Pundit::NotAuthorizedError
        end
        @pagy, @events = pagy(:offset, events)
        @events = @events.to_a
        PlatformAdminAccessLog.create!(actor: Current.user, subject_type: "ProductCategoryEventPage",
          subject_id: "index", reason: access_reason)
        PlatformAdminAccessLog.record_accesses!(actor: Current.user, subjects: @events, reason: access_reason)
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::StatementInvalid => error
      Rails.logger.error("Category journal access failed: #{error.class}")
      render plain: t("admin_categories.journal_unavailable"), status: :service_unavailable
    end

    def access
      authorize ProductCategoryEvent, :index?
      session.delete(:product_category_journal_access)
      reason = params[:access_reason]
      if reason.is_a?(String) && reason.strip.present? && reason.strip.length <= 500
        session[:product_category_journal_access] = {
          "reason" => reason.strip, "expires_at" => 10.minutes.from_now.to_i, "session_id" => Current.session.id
        }
        redirect_to admin_product_category_events_path
      else
        redirect_to admin_product_category_events_path, alert: t("admin_categories.reason_required")
      end
    end

    private
      def access_reason
        access = session[:product_category_journal_access]
        return unless access && access["expires_at"].to_i > Time.current.to_i && access["session_id"] == Current.session&.id

        access["reason"]
      end

      def no_store
        response.headers["Cache-Control"] = "private, no-store"
      end
  end
end
