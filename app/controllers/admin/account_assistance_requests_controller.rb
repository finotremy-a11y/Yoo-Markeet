module Admin
  class AccountAssistanceRequestsController < ApplicationController
    prepend_before_action :protect_response

    def index
      authorize AccountAssistanceRequest
      requests = policy_scope(AccountAssistanceRequest)
      @status = params.fetch(:status, "received")
      unless @status.in?(AccountAssistanceRequest::STATUSES + [ "all" ])
        return render plain: t("admin_assistance.invalid_filter"), status: :bad_request
      end
      return unless access_reason

      AccountAssistanceRequest.transaction do
        begin
          RetentionHold.authorize!(Current.user, lock: true)
        rescue SecurityError
          raise Pundit::NotAuthorizedError
        end
        requests = requests.where(status: @status) unless @status == "all"
        @pagy, @requests = pagy(:offset, requests.order(created_at: :desc, id: :desc))
        @requests = @requests.to_a
        PlatformAdminAccessLog.create!(actor: Current.user, subject_type: "AccountAssistanceRequestPage",
          subject_id: "index", reason: access_reason)
        # Bound inserts keep the reason filtered from SQL logs, unlike bulk inserts.
        @requests.each do |request|
          PlatformAdminAccessLog.record_access!(actor: Current.user, subject: request, reason: access_reason)
        end
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::StatementInvalid => error
      Rails.logger.error("Account assistance access failed: #{error.class}")
      render plain: t("admin_assistance.unavailable"), status: :service_unavailable
    end

    def access
      authorize AccountAssistanceRequest
      session.delete(:account_assistance_access)
      reason = params[:access_reason]
      if reason.is_a?(String) && reason.strip.present? && reason.strip.length <= 500
        session[:account_assistance_access] = {
          "reason" => reason.strip, "expires_at" => 10.minutes.from_now.to_i, "session_id" => Current.session.id
        }
        redirect_to admin_account_assistance_requests_path
      else
        redirect_to admin_account_assistance_requests_path, alert: t("admin_assistance.reason_required")
      end
    end

    private
      def access_reason
        access = session[:account_assistance_access]
        return unless access && access["expires_at"].to_i > Time.current.to_i && access["session_id"] == Current.session&.id

        access["reason"]
      end

      def protect_response
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["Referrer-Policy"] = "no-referrer"
      end
  end
end
