class ConversationsController < ApplicationController
  include ModerationAccess
  around_action :without_tenant
  around_action :with_shop_read_context, only: %i[index new show refresh]
  around_action :with_locked_conversation, only: %i[show refresh]
  around_action :with_locked_staff_index, only: :index
  around_action :with_shop_creation_context, only: :create
  rate_limit to: 20, within: 3.minutes, only: :create, with: -> { redirect_to conversations_path, alert: t("flash.rate_limited") }
  rescue_from ActiveRecord::RecordNotFound, with: :render_refresh_not_found

  def index
    conversations = policy_scope(Conversation).order(updated_at: :desc, id: :desc)
    if Current.user.platform_admin?
      authorize Conversation, :index?
      reason = moderation_access_reason
      conversations = conversations.none unless reason
    end
    @pagy, @conversations = pagy(:offset, conversations)
    if reason
      @conversations.each do |conversation|
        ConversationAccess.authorize!(actor: Current.user, conversation:, reason:)
      end
    end
    response.headers["Cache-Control"] = "no-store"
  end

  def new
    @conversation = Conversation.new(scope_kind: params[:scope_kind].presence || "direct")
    authorize @conversation, :create?
  end

  def create
    authorize Conversation.new, :create?
    values = params.require(:conversation).permit(:scope_kind, :subject, :recipient_email, :group_id, :shop_id, :order_id)
    group = policy_scope(Group).find(values[:group_id]) if values[:scope_kind] == "group"
    shop = group&.shop
    if values[:scope_kind] == "shop"
      shop = policy_scope(Shop, policy_scope_class: PublicShopPolicy::Scope).find(values[:shop_id])
    end
    recipient = User.find_by(email_address: values[:recipient_email].to_s.strip.downcase) if values[:recipient_email].present?
    order = policy_scope(Order).find(values[:order_id]) if values[:order_id].present?
    conversation = ConversationWorkflow.create!(actor: Current.user, scope_kind: values[:scope_kind], subject: values[:subject],
      recipient:, group:, shop:, order:, access_reason: moderation_access_reason)
    redirect_to conversation_path(conversation), notice: t("messaging.created")
  rescue ConversationWorkflow::InvalidAction, ActiveRecord::RecordInvalid
    redirect_to new_conversation_path, alert: t("messaging.invalid")
  end

  def show
    load_conversation_messages
    if Rails.configuration.x.message_visibility_read_mode == "legacy"
      notices = MessageNotification.where(recipient_id: Current.user.id, message_id: @messages.map(&:id), app_status: "delivered")
      PersonalNotification.where(user_id: Current.user.id, message_notification_id: notices.select(:id), read_at: nil)
        .update_all(read_at: Time.current, updated_at: Time.current)
    end
    @message_key = SecureRandom.uuid
    response.headers["Cache-Control"] = "no-store"
  end

  def refresh
    load_conversation_messages
    unless @conversation.scope_kind == "shop" ||
        (Rails.configuration.x.shop_conversation_cable_enabled && !Current.user.platform_admin?) ||
        (@conversation.scope_kind == "support" && Current.user.platform_admin?)
      response.headers["Cache-Control"] = "no-store"
      return head :service_unavailable
    end

    response.headers["Cache-Control"] = "no-store"
    render json: {
      html: render_to_string(partial: "messages", formats: [ :html ]),
      latest: @latest_message_marker, version: @messages_version, page: @pagy.page
    }
  end

  def access
    authorize Conversation, :index?
    RetentionHold.authorize!(Current.user)
    grant_moderation_access
    redirect_to conversations_path, alert: (t("messaging.reason_required") unless moderation_access_reason)
  end

  private
    def request_authentication
      return head :unauthorized if action_name == "refresh"

      super
    end

    def render_forbidden
      return head :forbidden if action_name == "refresh"

      super
    end

    def render_refresh_not_found(error)
      raise error unless action_name == "refresh"

      response.headers["Cache-Control"] = "no-store"
      head :not_found
    end

    def track_session_activity?
      action_name != "refresh"
    end

    def load_conversation_messages
      @conversation = policy_scope(Conversation).includes(:shop, :group).find(params[:id])
      authorize @conversation, :show?
      ConversationAccess.authorize!(actor: Current.user, conversation: @conversation, reason: moderation_access_reason)
      visible = policy_scope(Message).where(conversation_id: @conversation.id)
      @pagy, @messages = pagy(:offset,
        visible.includes(:author, :weekly_offer, message_attachments: :blob).order(created_at: :desc, id: :desc))
      @visibility_read_enabled = Rails.configuration.x.message_visibility_read_mode == "visible"
      if @visibility_read_enabled
        @unread_message_ids = PersonalNotification.where(user_id: Current.user.id, read_at: nil)
          .joins(:message_notification)
          .where(message_notifications: { recipient_id: Current.user.id, app_status: "delivered", message_id: @messages.map(&:id) })
          .pluck("message_notifications.message_id").to_set
      end
      latest = visible.where(status: "published").reorder(published_at: :desc, id: :desc).pick(:published_at, :id)
      @latest_message_marker = latest ? "#{latest.first.iso8601(6)}:#{latest.last}" : ""
      version = [
        @pagy.page, @pagy.pages, @conversation.status, @conversation.shop&.cache_key_with_version,
        @conversation.group&.cache_key_with_version,
        Current.user.cache_key_with_version, Current.session.shop_context_version, policy(@conversation).update?,
        @unread_message_ids&.to_a&.sort,
        @messages.map { |message| [ message.cache_key_with_version, message.author.cache_key_with_version,
          message.message_attachments.map(&:cache_key_with_version) ] }
      ]
      @messages_version = Digest::SHA256.hexdigest(version.flatten.join("\0"))
    end

    def with_shop_creation_context
      values = params[:conversation]
      shop = Shop.find_by(id: values[:shop_id]) if values.is_a?(ActionController::Parameters) && values[:scope_kind] == "shop"
      ShopAccess.for(user: Current.user, shop:) ? with_shop_context_guard { yield } : yield
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end

    def with_locked_conversation
      conversation = policy_scope(Conversation).find(params[:id])
      Conversation.transaction do
        ConversationWorkflow.lock_actor!(Current.user, conversation:, track_activity: track_session_activity?)
        MessageWorkflow.lock_context!(conversation)
        raise Pundit::NotAuthorizedError unless ConversationPolicy.new(Current.user, conversation).show?

        yield
      end
    end

    def with_locked_staff_index
      return yield unless Current.user.active?

      Conversation.transaction do
        ConversationWorkflow.lock_actor!(Current.user)
        access = ShopAccess.resolve(user: Current.user)
        Shop.lock.find(access.shop.id) if access&.staff?
        yield
      end
    end
end
