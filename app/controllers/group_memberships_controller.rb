class GroupMembershipsController < ApplicationController
  around_action :without_tenant

  def destroy
    @group = policy_scope(Group).find(params[:group_id])
    @membership = @group.group_memberships.find(params[:id])
    authorize @membership
    GroupWorkflow.remove_member!(actor: Current.user, membership: @membership,
      reason: params.require(:reason))
    redirect_to group_path(@group), notice: t("groups.member_removed")
  rescue GroupWorkflow::InvalidAction, KeyError, ActiveRecord::RecordInvalid
    redirect_to group_path(@group), alert: t("groups.action_unavailable")
  end

  def leave
    @group = policy_scope(Group).find(params[:group_id])
    @membership = @group.group_memberships.find_by!(user_id: Current.user.id, status: "active")
    authorize @membership, :leave?
    GroupWorkflow.leave!(actor: Current.user, membership: @membership)
    redirect_to groups_path, notice: t("groups.left")
  rescue GroupWorkflow::InvalidAction, ActiveRecord::RecordInvalid
    redirect_to group_path(@group), alert: t("groups.action_unavailable")
  end

  def suspend
    @group = policy_scope(Group).find(params[:group_id])
    @membership = @group.group_memberships.find(params[:id])
    authorize @membership
    GroupWorkflow.suspend_administrator!(actor: Current.user, membership: @membership,
      reason: params.require(:reason))
    redirect_to group_path(@group), notice: t("groups.administrator_suspended")
  rescue GroupWorkflow::InvalidAction, KeyError, ActiveRecord::RecordInvalid
    redirect_to group_path(@group), alert: t("groups.action_unavailable")
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
