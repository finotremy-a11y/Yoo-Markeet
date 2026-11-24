class GroupDashboardsController < ApplicationController
  around_action :with_group

  def show
    authorize @group, :show?, policy_class: GroupDashboardPolicy
    response.headers["Cache-Control"] = "private, no-store"
    @member_count = policy_scope(GroupMembership).where(group_id: @group.id, shop_id: @group.shop_id, status: "active").count
    if @group.status.in?(%w[forming active])
      @invitation_count = policy_scope(GroupInvitation).where(group_id: @group.id, shop_id: @group.shop_id)
        .pending.where("expires_at > ?", Time.current).count
    end
    if @group.active?
      @next_delivery = policy_scope(GroupDelivery).where(group_id: @group.id, shop_id: @group.shop_id, status: "confirmed")
        .joins(:current_version).includes(:current_version)
        .where("group_delivery_versions.final_fulfillment_at >= ?", Time.current)
        .order("group_delivery_versions.final_fulfillment_at ASC", id: :asc).first
    end
    if @group.status.in?(%w[active suspended])
      @conversation = policy_scope(Conversation).find_by(group_id: @group.id, shop_id: @group.shop_id, scope_kind: "group")
    end
  end

  private
    def with_group
      group_id, shop_id = ActsAsTenant.without_tenant do
        memberships = policy_scope(GroupMembership).administrators.where(user_id: Current.user.id).select(:group_id)
        policy_scope(Group).where(id: memberships).where(id: params[:group_id]).pick(:id, :shop_id)
      end
      raise ActiveRecord::RecordNotFound unless group_id

      Group.transaction do
        Current.user.lock!("FOR NO KEY UPDATE")
        session = Session.lock.find_by(id: Current.session&.id, user_id: Current.user.id)
        raise Pundit::NotAuthorizedError unless Current.user.active? && session&.resume!

        Current.session = session
        shop = Shop.lock.find(shop_id)
        ActsAsTenant.with_tenant(shop) do
          @group = Group.lock.find(group_id)
          raise ActiveRecord::RecordNotFound unless GroupDashboardPolicy.new(Current.user, @group).show?

          yield
        end
      end
    end
end
