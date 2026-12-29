class GroupsController < ApplicationController
  around_action :with_group_tenant, only: %i[show update]
  around_action :without_tenant, only: %i[index new create]
  rate_limit to: 5, within: 24.hours, only: :create, with: -> { redirect_to groups_path, alert: t("flash.rate_limited") }

  def index
    @pagy, @groups = pagy(:offset, policy_scope(Group).order(:name, :id))
    @administrator_group_ids = policy_scope(GroupMembership).administrators.where(user_id: Current.user.id,
      group_id: @groups.map(&:id)).pluck(:group_id)
  end

  def new
    @group = Group.new(shop: Current.user.shop)
    authorize @group
  end

  def create
    authorize Group.new(shop: Current.user.shop), :create?
    @group = GroupWorkflow.create!(
      actor: Current.user, shop: Current.user.shop,
      name: group_params.fetch(:name),
      invitation_email: consent_params.fetch(:designated_email),
      consent_attributes: consent_params
    )
    redirect_to group_path(@group), notice: t("groups.created")
  rescue GroupWorkflow::InvalidAction, GroupWorkflow::LimitExceeded, ActiveRecord::RecordInvalid
    @group ||= Group.new
    @group.errors.add(:base, t("groups.action_unavailable"))
    render :new, status: :unprocessable_entity
  end

  def show
    authorize @group
    response.headers["Cache-Control"] = "private, no-store"
    @memberships_pagy, @memberships = pagy(:offset,
      @group.group_memberships.includes(:user).where(status: %w[active suspended]).order(:role, :id),
      page_key: "members_page")
    @invitations_pagy, @invitations = pagy(:offset,
      @group.group_invitations.pending.where("expires_at > ?", Time.current).order(created_at: :desc),
      page_key: "invitations_page")
    @events_pagy, @events = pagy(:offset, @group.group_events.order(occurred_at: :desc, id: :desc), page_key: "events_page")
    @notifications = @group.group_notifications.where(recipient_id: Current.user.id).includes(:group_event).order(id: :desc).limit(10)
    @points = FulfillmentPoint.where(active: true).order(:name, :id)
    @membership = @group.group_memberships.find_by(user_id: Current.user.id, status: "active")
  end

  def update
    authorize @group
    GroupWorkflow.update_group!(actor: Current.user, group: @group, attributes: group_params)
    redirect_to group_path(@group), notice: t("groups.updated")
  rescue GroupWorkflow::InvalidAction, ActiveRecord::RecordInvalid
    redirect_to group_path(@group), alert: t("groups.action_unavailable")
  end

  private
    def with_group_tenant
      @group = ActsAsTenant.without_tenant { policy_scope(Group).find(params[:id]) }
      ActsAsTenant.with_tenant(@group.shop) { yield }
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end

    def group_params
      params.require(:group).permit(:name, :fulfillment_point_id)
    end

    def consent_params
      params.require(:consent).permit(:designated_email, :representative_name, :representative_role,
        :confirmation_channel, :confirmed_at)
    end
end
