class ApplicationController < ActionController::Base
  include Authentication
  include Pundit::Authorization
  include Pagy::Method

  before_action :set_pagy_locale
  after_action :verify_authorized, unless: -> { action_name == "index" }
  after_action :verify_policy_scoped, if: -> { action_name == "index" }
  rescue_from Pundit::NotAuthorizedError, with: :render_forbidden

  allow_browser versions: :modern
  stale_when_importmap_changes

  private
    def pundit_user
      Current.user
    end

    def require_verified_email
      return if Current.user&.email_verified?

      if request.format.json?
        render json: { error: t("flash.accounts.email_verification_required") }, status: :forbidden
      else
        redirect_to account_path, alert: t("flash.accounts.email_verification_required")
      end
    end

    def set_pagy_locale
      Pagy::I18n.locale = I18n.locale
    end

    def render_forbidden
      render "errors/forbidden", status: :forbidden
    end
end
