module Admin
  class ShopsController < ApplicationController
    prepend_before_action :protect_response

    def index
      authorize Shop, policy_class: AdminShopPolicy
      shops = policy_scope(Shop, policy_scope_class: AdminShopPolicy::Scope)
      @status = params.fetch(:status, "open")
      unless %w[open closed all].include?(@status)
        return render plain: t("admin_shops.invalid_filter"), status: :bad_request
      end
      return unless access_reason

      Shop.transaction do
        begin
          RetentionHold.authorize!(Current.user, lock: true)
        rescue SecurityError
          raise Pundit::NotAuthorizedError
        end
        shops = shops.where(closed_at: nil) if @status == "open"
        shops = shops.where.not(closed_at: nil) if @status == "closed"
        shops = shops.select(:id, :name, :created_at, :closed_at).order(created_at: :desc, id: :desc)
        @pagy, @shops = pagy(:offset, shops)
        @shops = @shops.to_a
        PlatformAdminAccessLog.create!(actor: Current.user, subject_type: "ShopPage",
          subject_id: "index", reason: access_reason)
        # Bound inserts keep the reason filtered from SQL logs, unlike bulk inserts.
        @shops.each do |shop|
          PlatformAdminAccessLog.record_access!(actor: Current.user, subject: shop, reason: access_reason)
        end
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::StatementInvalid => error
      Rails.logger.error("Administrative shop access failed: #{error.class}")
      render plain: t("admin_shops.unavailable"), status: :service_unavailable
    end

    def access
      authorize Shop, policy_class: AdminShopPolicy
      session.delete(:admin_shop_access)
      reason = params[:access_reason]
      if reason.is_a?(String) && reason.strip.present? && reason.strip.length <= 500
        session[:admin_shop_access] = {
          "reason" => reason.strip, "expires_at" => 10.minutes.from_now.to_i, "session_id" => Current.session.id
        }
        redirect_to admin_shops_path
      else
        redirect_to admin_shops_path, alert: t("admin_shops.reason_required")
      end
    end

    private
      def access_reason
        access = session[:admin_shop_access]
        return unless access && access["expires_at"].to_i > Time.current.to_i && access["session_id"] == Current.session&.id

        access["reason"]
      end

      def protect_response
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["Referrer-Policy"] = "no-referrer"
      end
  end
end
