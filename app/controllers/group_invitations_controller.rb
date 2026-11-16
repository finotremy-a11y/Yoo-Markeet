class GroupInvitationsController < ApplicationController
  around_action :without_tenant

  rate_limit to: 20, within: 1.hour, only: :create, with: -> { redirect_to groups_path, alert: t("flash.rate_limited") }

  def create
    @group = policy_scope(Group).find(params[:group_id])
    role = invitation_params.fetch(:role)
    @invitation = GroupInvitation.new(group: @group, shop: @group.shop, role:)
    authorize @invitation
    GroupWorkflow.invite!(
      actor: Current.user, group: @group, email: invitation_params.fetch(:recipient_email), role:,
      consent_attributes: role.in?(%w[primary deputy]) ? consent_params : nil
    )
    redirect_to group_path(@group), notice: t("groups.invitation_sent")
  rescue GroupWorkflow::LimitExceeded
    redirect_to group_path(@group), alert: t("groups.invitation_limit")
  rescue GroupWorkflow::InvalidAction, ActiveRecord::RecordInvalid, KeyError
    redirect_to group_path(@group), alert: t("groups.action_unavailable")
  end

  def show
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "no-referrer"
    @invitation = GroupInvitation.find_by!(token_digest: Digest::SHA256.hexdigest(params[:token].to_s))
    ActsAsTenant.with_tenant(@invitation.shop) do
      authorize @invitation
      @group = @invitation.group
    end
  end

  def accept
    @invitation = GroupInvitation.find_by!(token_digest: Digest::SHA256.hexdigest(params[:token].to_s))
    authorize @invitation, :show?
    GroupWorkflow.accept_invitation!(actor: Current.user, token: params[:token])
    redirect_to groups_path, notice: t("groups.invitation_accepted")
  rescue GroupWorkflow::InvalidAction, Pundit::NotAuthorizedError, ActiveRecord::RecordNotFound
    redirect_to groups_path, alert: t("groups.invalid_invitation")
  end

  def destroy
    @group = policy_scope(Group).find(params[:group_id])
    @invitation = @group.group_invitations.find(params[:id])
    authorize @invitation
    GroupWorkflow.revoke_invitation!(actor: Current.user, invitation: @invitation)
    redirect_to group_path(@group), notice: t("groups.invitation_revoked")
  rescue GroupWorkflow::InvalidAction, ActiveRecord::RecordInvalid
    redirect_to group_path(@group), alert: t("groups.action_unavailable")
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end

    def invitation_params
      inputs = params.require(:group_invitation)
      raise ActionController::BadRequest unless inputs.is_a?(ActionController::Parameters)

      { role: inputs.fetch(:role).to_s, recipient_email: inputs.fetch(:recipient_email).to_s }
    end

    def consent_params
      params.require(:consent).permit(:representative_name, :representative_role, :confirmation_channel, :confirmed_at)
    end
end
