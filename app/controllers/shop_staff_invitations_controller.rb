class ShopStaffInvitationsController < ApplicationController
  around_action :without_tenant
  rate_limit to: 10, within: 15.minutes, only: :accept, with: -> { redirect_to root_path, alert: t("flash.rate_limited") }

  def show
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "no-referrer"
    @invitation = find_invitation
    authorize @invitation
  end

  def accept
    invitation = begin
      find_invitation
    rescue ActiveRecord::RecordNotFound
      skip_authorization
      return redirect_to root_path, alert: t("shop_staff.invalid_invitation")
    end
    authorize invitation, :show?
    ShopStaffWorkflow.accept!(actor: Current.user, token: params[:token].to_s)
    redirect_to root_path, notice: t("shop_staff.invitation_accepted")
  rescue ShopStaffWorkflow::InvalidAction, Pundit::NotAuthorizedError, ActiveRecord::RecordNotFound
    redirect_to root_path, alert: t("shop_staff.invalid_invitation")
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end

    def find_invitation
      ShopStaffInvitation.find_by!(token_digest: ShopStaffInvitation.digest(params[:token].to_s))
    end
end
