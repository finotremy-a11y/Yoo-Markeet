module Admin
  class FulfillmentPointsController < ApplicationController
    prepend_before_action :protect_response
    around_action :without_tenant

    def index
      authorize FulfillmentPoint, policy_class: AdminFulfillmentPointPolicy
      points = policy_scope(FulfillmentPoint, policy_scope_class: AdminFulfillmentPointPolicy::Scope)
      @status = params.fetch(:status, "all")
      unless %w[active inactive all].include?(@status)
        return render plain: t("admin_fulfillment_points.invalid_filter"), status: :bad_request
      end
      return unless access_reason

      FulfillmentPoint.transaction do
        authorize_locked!
        points = points.where(active: @status == "active") unless @status == "all"
        @pagy, @points = pagy(:offset, points.select(:id, :shop_id, :name, :mode, :active, :created_at)
          .order(created_at: :desc, id: :desc))
        @points = @points.to_a
        @shops = Shop.where(id: @points.map(&:shop_id)).select(:id, :name).index_by(&:id)
        PlatformAdminAccessLog.create!(actor: Current.user, subject_type: "FulfillmentPointPage",
          subject_id: "index", reason: access_reason)
        @points.each do |point|
          audit!(point)
          audit!(@shops.fetch(point.shop_id))
        end
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::StatementInvalid => error
      unavailable(error)
    end

    def show
      points = policy_scope(FulfillmentPoint, policy_scope_class: AdminFulfillmentPointPolicy::Scope)
      unless access_reason
        authorize FulfillmentPoint, :show?, policy_class: AdminFulfillmentPointPolicy
        return redirect_to admin_fulfillment_points_path
      end

      FulfillmentPoint.transaction do
        authorize_locked!
        @point = points.select(:id, :shop_id, :name, :mode, :active, :created_at, :location, :fee_cents)
          .lock.find(params[:id])
        authorize @point, policy_class: AdminFulfillmentPointPolicy
        @shop = Shop.select(:id, :name).find(@point.shop_id)
        audit!(@point)
        audit!(@shop)
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::StatementInvalid => error
      unavailable(error)
    end

    def access
      authorize FulfillmentPoint, policy_class: AdminFulfillmentPointPolicy
      session.delete(:admin_fulfillment_point_access)
      reason = params[:access_reason]
      if reason.is_a?(String) && reason.strip.present? && reason.strip.length <= 500
        session[:admin_fulfillment_point_access] = {
          "reason" => reason.strip, "expires_at" => 10.minutes.from_now.to_i, "session_id" => Current.session.id
        }
        redirect_to admin_fulfillment_points_path
      else
        redirect_to admin_fulfillment_points_path, alert: t("admin_fulfillment_points.reason_required")
      end
    end

    private
      def authorize_locked!
        RetentionHold.authorize!(Current.user, lock: true)
      rescue SecurityError
        raise Pundit::NotAuthorizedError
      end

      def audit!(subject)
        PlatformAdminAccessLog.record_access!(actor: Current.user, subject:, reason: access_reason)
      end

      def access_reason
        access = session[:admin_fulfillment_point_access]
        return unless access && access["expires_at"].to_i > Time.current.to_i && access["session_id"] == Current.session&.id

        access["reason"]
      end

      def unavailable(error)
        Rails.logger.error("Administrative fulfillment point access failed: #{error.class}")
        render plain: t("admin_fulfillment_points.unavailable"), status: :service_unavailable
      end

      def protect_response
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["Referrer-Policy"] = "no-referrer"
      end

      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end
