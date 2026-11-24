class CommunicationsController < ApplicationController
  around_action :with_shop_read_context, only: %i[index new edit show preview]
  around_action :with_locked_staff_access, only: %i[index new edit show]
  around_action :with_shop_communication_context, only: %i[create update confirm]

  def index
    communications = policy_scope(Communication).includes(:shop, :author)
      .order(created_at: :desc, id: :desc)
    @pagy, @communications = pagy(:offset, communications)
    response.headers["Cache-Control"] = "no-store"
  end

  def new
    scope_kind = params[:scope_kind].presence || (Current.user.platform_admin? ? "platform" : "shop")
    category = scope_kind == "platform" ? "shop_news" : "group_announcements"
    @communication = Communication.new(scope_kind:, category:,
      target_kind: scope_kind == "platform" ? "platform_users" : "groups")
    authorize @communication, :create?
    load_target_options
  end

  def create
    values = communication_params
    communication = CommunicationWorkflow.create!(actor: Current.user, scope_kind: values[:scope_kind],
      category: values[:category], target_kind: values[:target_kind], target_ids: target_ids_param,
      target_shop_id: target_shop_id_param, subject: values[:subject], body: values[:body],
      idempotency_key: values[:idempotency_key])
    authorize communication, :update?
    redirect_to edit_communication_path(communication), notice: t("communications.draft_created")
  rescue CommunicationWorkflow::InvalidAction, ActiveRecord::RecordInvalid, Pundit::NotAuthorizedError
    @communication = Communication.new(scope_kind: values&.[](:scope_kind), category: values&.[](:category),
      target_kind: values&.[](:target_kind), target_shop_id: target_shop_id_param)
    authorize @communication, :create?
    load_target_options
    flash.now[:alert] = t("communications.invalid")
    render :new, status: :unprocessable_entity
  end

  def edit
    @communication = policy_scope(Communication).find(params[:id])
    authorize @communication, :update?
    load_target_options
  end

  def update
    @communication = policy_scope(Communication).find(params[:id])
    authorize @communication, :update?
    values = communication_params
    CommunicationWorkflow.update!(actor: Current.user, communication: @communication,
      expected_revision: values[:revision], category: values[:category], target_kind: values[:target_kind],
      target_ids: target_ids_param, target_shop_id: target_shop_id_param,
      subject: values[:subject], body: values[:body])
    redirect_to edit_communication_path(@communication), notice: t("communications.draft_updated")
  rescue CommunicationWorkflow::InvalidAction, ActiveRecord::RecordInvalid
    load_target_options
    flash.now[:alert] = t("communications.invalid")
    render :edit, status: :unprocessable_entity
  end

  def show
    @communication = policy_scope(Communication).find(params[:id])
    authorize @communication
    @recipient_counts = if @communication.author_id == Current.user.id
      @communication.communication_recipients.group(:channel, :status).count
    end
    response.headers["Cache-Control"] = "no-store"
  end

  def preview
    @communication = policy_scope(Communication).find(params[:id])
    authorize @communication, :preview?
    preview = CommunicationWorkflow.preview!(actor: Current.user, communication: @communication)
    @token, @counts, @recipient_count = preview.values_at(:token, :counts, :recipient_count)
    @candidate_count, @publication_group_count, @publication_member_count =
      preview.values_at(:candidate_count, :publication_group_count, :publication_member_count)
    @target_names = target_names
    @target_audience = target_audience
    response.headers["Cache-Control"] = "no-store"
  rescue CommunicationWorkflow::InvalidAction, Pundit::NotAuthorizedError
    redirect_to edit_communication_path(@communication), alert: t("communications.preview_unavailable")
  end

  def confirm
    @communication = policy_scope(Communication).find(params[:id])
    authorize @communication, :confirm?
    CommunicationWorkflow.confirm!(actor: Current.user, communication: @communication, token: params[:token],
      shop_sender_first_name: params[:shop_sender_first_name])
    redirect_to communication_path(@communication), notice: t("communications.confirmed")
  rescue CommunicationWorkflow::InvalidAction, Pundit::NotAuthorizedError
    redirect_to edit_communication_path(@communication), alert: t("communications.preview_stale")
  end

  private
    def with_shop_communication_context
      shop_scope = if action_name == "create"
        params[:communication].is_a?(ActionController::Parameters) && params[:communication][:scope_kind] == "shop"
      else
        Communication.where(id: params[:id]).pick(:scope_kind) == "shop"
      end
      shop_scope ? with_shop_context_guard { yield } : yield
    end

    def with_locked_staff_access
      return yield unless Current.user.active?

      Communication.transaction do
        ConversationWorkflow.lock_actor!(Current.user)
        access = ShopAccess.resolve(user: Current.user)
        Shop.lock.find(access.shop.id) if access&.staff?
        yield
      end
    end

    def communication_params
      params.require(:communication).permit(:scope_kind, :category, :target_kind, :subject, :body,
        :idempotency_key, :revision)
    end

    def target_ids_param
      raw = params.require(:communication)[:target_ids]
      return raw.reject(&:blank?) if raw.is_a?(Array)
      return raw.split(/[,\s]+/).reject(&:blank?) if raw.is_a?(String)

      []
    end

    def target_shop_id_param
      params.require(:communication)[:target_shop_id]
    end

    def load_target_options
      access = ShopAccess.resolve(user: Current.user)
      @groups = if @communication.scope_kind == "shop" && access
        ActsAsTenant.with_tenant(access.shop) { Group.where(status: "active").order(:name, :id).to_a }
      else
        []
      end
      @target_shops = if @communication.scope_kind == "platform" && Current.user.platform_admin?
        Shop.where(closed_at: nil).order(:name, :id).to_a
      else
        []
      end
      @idempotency_key = @communication.idempotency_key.presence || SecureRandom.uuid
    end

    def target_names
      return [] unless @communication.target_kind == "groups"

      ActsAsTenant.with_tenant(@communication.shop) do
        Group.where(id: @communication.target_ids).order(:name, :id).pluck(:name)
      end
    end

    def target_audience
      return unless @communication.scope_kind == "platform"

      if @communication.target_kind == "platform_shop_accounts"
        shop_name = Shop.where(id: @communication.target_shop_id, closed_at: nil).pick(:name)
        return t("communications.platform_shop_accounts_audience",
          shop: shop_name || t("communications.unknown_shop"))
      end

      t("communications.target_kinds.#{@communication.target_kind}")
    end
end
