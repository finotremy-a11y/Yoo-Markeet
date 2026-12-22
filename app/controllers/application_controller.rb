class ApplicationController < ActionController::Base
  include Authentication
  include Pundit::Authorization
  include Pagy::Method
  include ShopContextGuard

  before_action :set_pagy_locale
  before_action :initialize_shop_context
  after_action :prevent_shop_context_cache
  after_action :verify_authorized, unless: -> { action_name == "index" }
  after_action :verify_policy_scoped, if: -> { action_name == "index" }
  rescue_from Pundit::NotAuthorizedError, with: :render_forbidden
  rescue_from ShopSelection::StaleContext, with: :render_stale_shop_context
  rescue_from ShopSelection::Busy, with: :render_busy_shop_context
  rescue_from ShopSelection::LockLost, with: :render_lost_shop_context

  allow_browser versions: :modern
  stale_when_importmap_changes

  private
    helper_method :shop_context_present?

    def initialize_shop_context
      return if controller_path == "shop_selections" && action_name == "update"

      if Current.session
        ShopSelection.bootstrap!(user: Current.user, session: Current.session, track_activity: track_session_activity?)
      end
    end

    def track_session_activity?
      true
    end

    def shop_context_present?
      return false unless Current.session && Current.user

      @shop_context_present ||= Current.session.shop_context_version.positive? ||
        ShopAccess.available(user: Current.user).exists?
    end

    def prevent_shop_context_cache
      return unless request.get? && shop_context_present?
      return if response.headers["Cache-Control"].to_s.include?("no-store")

      response.headers["Cache-Control"] = "private, no-store"
    end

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
      Current.user&.reload
      render "errors/forbidden", status: :forbidden
    end

    def render_stale_shop_context
      render plain: t("shop_selection.errors.stale"), status: :conflict
    end

    def render_busy_shop_context
      render plain: t("shop_selection.errors.busy"), status: :conflict
    end

    def render_lost_shop_context
      render plain: t("shop_selection.errors.lock_lost"), status: :conflict
    end
end
