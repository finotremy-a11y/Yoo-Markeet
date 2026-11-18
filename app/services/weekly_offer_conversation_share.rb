class WeeklyOfferConversationShare
  class InvalidAction < StandardError; end
  class StalePreview < InvalidAction; end

  def self.preview!(actor:, offer:, group_ids:)
    new(actor, offer).preview!(group_ids:)
  end

  def self.share!(actor:, offer:, token:)
    new(actor, offer).share!(token:)
  end

  def initialize(actor, offer)
    @actor, @offer = actor, offer
  end

  def preview!(group_ids:)
    result = nil
    in_transaction do
      ids = normalize_ids(group_ids)
      groups = lock_groups!(ids)
      lock_offer!
      result = { token: verifier.generate(payload(groups), expires_in: 30.minutes, purpose: "weekly-offer-conversation-share"),
        groups: groups.map { |group| { id: group.id, name: group.name } } }
    end
    result
  end

  def share!(token:)
    messages = []
    in_transaction do
      data = verifier.verified(token.to_s, purpose: "weekly-offer-conversation-share")
      raise StalePreview unless valid_payload?(data)

      groups = lock_groups!(data.fetch("group_ids"))
      lock_offer!
      raise StalePreview unless data == payload(groups)
      groups.each do |group|
        conversation = Conversation.find_by(group_id: group.id)
        conversation ||= Conversation.create!(scope_kind: "group", shop: @shop, group:,
          created_by: @actor, subject: group.name)
        key = "weekly-offer:#{@offer.id}:revision:#{@offer.revision}"
        body = I18n.t("communications.weekly_offer_message", title: @offer.title)
        existing = conversation.messages.find_by(author_id: @actor.id, idempotency_key: key)
        if existing
          raise InvalidAction unless existing.weekly_offer_id == @offer.id && existing.body == body

          messages << existing
          next
        end
        messages << conversation.messages.create!(author: @actor, weekly_offer: @offer,
          body:, idempotency_key: key, status: "published", published_at: Time.current)
      end
    end
    messages
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
    raise InvalidAction
  end

  private
    def in_transaction
      raise Pundit::NotAuthorizedError unless @actor&.id && Current.session&.user_id == @actor.id

      ActsAsTenant.without_tenant do
        Communication.transaction do
          ConversationWorkflow.lock_actor!(@actor)
          @shop = Shop.lock.find(@offer.shop_id)
          raise Pundit::NotAuthorizedError unless @actor.seller? && @shop.user_id == @actor.id && @shop.closed_at.nil?
          ActsAsTenant.with_tenant(@shop) do
            @offer = WeeklyOffer.find_by(id: @offer.id, shop_id: @shop.id)
            raise InvalidAction unless @offer&.published? && @offer.shop_id == @shop.id
            yield
          end
        end
      end
    end

    def normalize_ids(values)
      ids = Array(values).reject(&:blank?).map do |value|
        raise InvalidAction unless value.to_s.match?(/\A[1-9]\d{0,18}\z/)

        value.to_i
      end.uniq.sort
      raise InvalidAction if ids.empty? || ids.size > CommunicationWorkflow::MAX_GROUP_TARGETS

      ids
    end

    def lock_groups!(ids)
      groups = Group.where(id: ids).order(:id).lock.to_a
      targets = @offer.weekly_offer_targets.pluck(:group_id)
      raise InvalidAction unless groups.size == ids.size && groups.all? do |group|
        group.shop_id == @shop.id && group.active? && targets.include?(group.id)
      end

      groups
    end

    def lock_offer!
      @offer = WeeklyOffer.lock.find_by(id: @offer.id, shop_id: @shop.id)
      raise StalePreview unless @offer&.published?
    end

    def payload(groups)
      {
        "actor_id" => @actor.id,
        "session_id" => Current.session.id,
        "shop_id" => @shop.id,
        "offer_id" => @offer.id,
        "revision" => @offer.revision,
        "content_digest" => Digest::SHA256.hexdigest([ @offer.title, @offer.body, @offer.published_at&.iso8601(6) ].to_json),
        "group_ids" => groups.map(&:id).sort,
        "groups" => groups.map { |group| [ group.id, group.name, group.status, group.revision ] }
      }
    end

    def valid_payload?(data)
      data.is_a?(Hash) && data["actor_id"] == @actor.id && data["session_id"] == Current.session.id &&
        data["shop_id"] == @offer.shop_id && data["offer_id"] == @offer.id && data["revision"] == @offer.revision
    end

    def verifier
      Rails.application.message_verifier("weekly-offer-conversation-share")
    end
end
