module Admin
  class AccountsController < ApplicationController
    prepend_before_action :protect_response

    def index
      authorize User, policy_class: AdminAccountPolicy
      accounts = policy_scope(User, policy_scope_class: AdminAccountPolicy::Scope)
      @status = params.fetch(:status, "all")
      unless %w[active suspended closed all].include?(@status)
        return render plain: t("admin_accounts.invalid_filter"), status: :bad_request
      end
      return unless access_reason

      User.transaction do
        begin
          RetentionHold.authorize!(Current.user, lock: true)
        rescue SecurityError
          raise Pundit::NotAuthorizedError
        end
        accounts = accounts.where(account_closed_at: nil, moderation_suspended_at: nil) if @status == "active"
        accounts = accounts.where(account_closed_at: nil).where.not(moderation_suspended_at: nil) if @status == "suspended"
        accounts = accounts.where.not(account_closed_at: nil) if @status == "closed"
        accounts = accounts.select(:id, :email_address, :email_verified_at, :account_closed_at,
          :moderation_suspended_at, :created_at).order(created_at: :desc, id: :desc)
        @pagy, @accounts = pagy(:offset, accounts)
        @accounts = @accounts.to_a
        PlatformAdminAccessLog.create!(actor: Current.user, subject_type: "UserPage",
          subject_id: "index", reason: access_reason)
        @accounts.each do |account|
          PlatformAdminAccessLog.record_access!(actor: Current.user, subject: account, reason: access_reason)
        end
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::StatementInvalid => error
      Rails.logger.error("Administrative account access failed: #{error.class}")
      render plain: t("admin_accounts.unavailable"), status: :service_unavailable
    end

    def access
      authorize User, policy_class: AdminAccountPolicy
      session.delete(:admin_account_access)
      reason = params[:access_reason]
      if reason.is_a?(String) && reason.strip.present? && reason.strip.length <= 500
        session[:admin_account_access] = {
          "reason" => reason.strip, "expires_at" => 10.minutes.from_now.to_i, "session_id" => Current.session.id
        }
        redirect_to admin_accounts_path
      else
        redirect_to admin_accounts_path, alert: t("admin_accounts.reason_required")
      end
    end

    private
      def access_reason
        access = session[:admin_account_access]
        return unless access && access["expires_at"].to_i > Time.current.to_i && access["session_id"] == Current.session&.id

        access["reason"]
      end

      def protect_response
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["Referrer-Policy"] = "no-referrer"
      end
  end
end
