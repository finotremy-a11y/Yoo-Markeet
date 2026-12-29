class BuyerDashboardsController < ApplicationController
  include ConversationIndexContext
  include ModerationAccess

  around_action :without_tenant
  around_action :with_shop_read_context
  around_action :with_locked_conversation_index

  def show
    authorize :buyer_dashboard, :show?
    response.headers["Cache-Control"] = "private, no-store"

    orders = policy_scope(Order)
    @ongoing_orders_count = orders.ongoing.count
    @orders_pagy, @orders = pagy(:offset, orders.includes(:shop).order(created_at: :desc, id: :desc),
      limit: 4, client_limit: false, page_key: "orders_page")

    @cart_lines_count = policy_scope(CartItem).count
    memberships = GroupMembership.active.where(user_id: Current.user.id).select(:group_id)
    member_groups = policy_scope(Group).where(id: memberships)
    @joined_groups_count = member_groups.count
    groups = member_groups.where(status: "active")
    offers = policy_scope(WeeklyOffer).where(status: %w[published closed])
    targets = WeeklyOfferTarget.where(group_id: groups.select(:id), weekly_offer_id: offers.select(:id))
      .joins(:weekly_offer).includes(:group, :weekly_offer)
      .order("weekly_offers.week_starts_on DESC", id: :desc)
    @weekly_pagy, @weekly_targets = pagy(:offset, targets, limit: 4, client_limit: false, page_key: "weekly_page")

    @unread_message_notifications = policy_scope(PersonalNotification).unread.where(kind: "message")
      .joins(message_notification: { message: :conversation }).count
    conversations = policy_scope(Conversation).order(updated_at: :desc, id: :desc)
    if Current.user.platform_admin?
      authorize Conversation, :index?
      reason = moderation_access_reason
      @conversation_reason_required = reason.blank?
      conversations = conversations.none if @conversation_reason_required
    end
    @conversations_pagy, @conversations = pagy(:offset, conversations.includes(:shop),
      limit: 4, client_limit: false, page_key: "conversations_page")
    if reason
      @conversations.each do |conversation|
        ConversationAccess.authorize!(actor: Current.user, conversation:, reason:)
      end
    end
    @last_messages = policy_scope(Message).where(conversation_id: @conversations.map(&:id))
      .select("DISTINCT ON (messages.conversation_id) messages.id, messages.conversation_id, messages.author_id, " \
        "messages.shop_sender_first_name, messages.created_at, messages.status")
      .order("messages.conversation_id, messages.created_at DESC, messages.id DESC")
      .includes(:author).index_by(&:conversation_id)
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
