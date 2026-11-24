class CommunicationWorkflow
  class InvalidAction < StandardError; end
  class StalePreview < InvalidAction; end

  PREVIEW_TTL = 30.minutes
  MAX_GROUP_TARGETS = 100
  MAX_PLATFORM_TARGETS = 1_000

  def self.create!(actor:, scope_kind:, category:, target_kind:, target_ids:, subject:, body:, idempotency_key:,
    target_shop_id: nil)
    new(actor).create!(scope_kind:, category:, target_kind:, target_ids:, subject:, body:, idempotency_key:,
      target_shop_id:)
  end

  def self.update!(actor:, communication:, expected_revision:, category:, target_kind:, target_ids:, subject:, body:,
    target_shop_id: nil)
    new(actor).update!(communication:, expected_revision:, category:, target_kind:, target_ids:, subject:, body:,
      target_shop_id:)
  end

  def self.preview!(actor:, communication:)
    new(actor).preview!(communication:)
  end

  def self.confirm!(actor:, communication:, token:, shop_sender_first_name: nil)
    new(actor).confirm!(communication:, token:, shop_sender_first_name:)
  end

  def self.delivery_context(communication_recipient)
    communication = communication_recipient.communication
    valid_groups = communication_recipient.communication_recipient_groups.includes(:group).select do |context|
      membership = context.group.group_memberships.find_by(user_id: communication_recipient.user_id, status: "active")
      context.group.active? && membership&.joined_at == context.membership_joined_at
    end
    valid = case communication.target_kind
    when "groups"
      valid_groups.any?
    when "shop_followers"
      ActsAsTenant.with_tenant(communication.shop) do
        ShopFollow.where(shop_id: communication.shop_id, user_id: communication_recipient.user_id)
          .lock.first.present?
      end
    when *Communication::PLATFORM_TARGET_KINDS
      communication.communication_targets.exists?(user_id: communication_recipient.user_id)
    else
      false
    end
    [ valid, valid_groups ]
  end

  def initialize(actor)
    @actor = actor
  end

  def create!(scope_kind:, category:, target_kind:, target_ids:, subject:, body:, idempotency_key:, target_shop_id: nil)
    communication = nil
    with_actor_session(scope_kind:) do |shop|
      scope_kind = scope_kind.to_s
      normalized_ids = normalize_ids(target_ids, target_kind)
      normalized_shop_id = normalize_target_shop_id(target_shop_id, target_kind)
      existing = Communication.find_by(author_id: @actor.id, idempotency_key:)
      if existing
        raise InvalidAction unless draft_matches?(existing, scope_kind:, category:, target_kind:, normalized_ids:,
          normalized_shop_id:, subject:, body:)

        communication = existing
        next
      end
      lock_targets!(shop, target_kind, normalized_ids, target_shop_id: normalized_shop_id)
      communication = Communication.create!(scope_kind:, shop:, author: @actor, category:, target_kind:,
        target_shop_id: normalized_shop_id, subject:, body:, idempotency_key:)
      create_targets!(communication, normalized_ids)
    end
    communication
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
    raise InvalidAction
  end

  def update!(communication:, expected_revision:, category:, target_kind:, target_ids:, subject:, body:,
    target_shop_id: nil)
    result = nil
    with_actor_session(communication:) do |shop|
      reference = Communication.find_by(id: communication.id, author_id: @actor.id)
      raise InvalidAction unless reference&.draft?

      raise InvalidAction unless reference.shop_id == shop&.id
      normalized_ids = normalize_ids(target_ids, target_kind)
      normalized_shop_id = normalize_target_shop_id(target_shop_id, target_kind)
      lock_targets!(shop, target_kind, normalized_ids, communication: reference, target_shop_id: normalized_shop_id)
      lock_source!(reference)
      communication = Communication.lock.find_by(id: reference.id, author_id: @actor.id)
      raise InvalidAction unless communication&.draft? && communication.revision == reference.revision &&
        expected_revision.to_s == communication.revision.to_s
      previous = communication.attributes.slice("category", "target_kind", "target_shop_id", "subject", "body")
      current = { "category" => category.to_s, "target_kind" => target_kind.to_s,
        "target_shop_id" => normalized_shop_id,
        "subject" => subject.to_s, "body" => body.to_s }
      if previous != current || communication.target_ids != normalized_ids
        communication.assign_attributes(current.merge("revision" => communication.revision + 1))
        communication.save!
        communication.communication_targets.destroy_all
        create_targets!(communication, normalized_ids)
      end
      result = communication
    end
    result
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
    raise InvalidAction
  end

  def preview!(communication:)
    result = nil
    with_actor_session(communication:) do |shop|
      reference = Communication.find_by(id: communication.id, author_id: @actor.id)
      raise InvalidAction unless reference&.draft?

      raise InvalidAction unless reference.shop_id == shop&.id
      lock_targets!(shop, reference.target_kind, reference.target_ids, communication: reference,
        target_shop_id: reference.target_shop_id)
      lock_source!(reference)
      communication = Communication.lock.find_by(id: reference.id, author_id: @actor.id)
      raise StalePreview unless communication&.draft? && communication.revision == reference.revision
      ensure_source_current!(communication)
      candidates = audience_candidates(communication)
      manifest = recipient_manifest(communication, candidates:)
      publication = publication_context(communication, candidates)
      digest = manifest_digest([ manifest, publication, candidate_snapshot(candidates) ])
      payload = {
        "communication_id" => communication.id,
        "actor_id" => @actor.id,
        "session_id" => @session.id,
        "revision" => communication.revision,
        "content_digest" => content_digest(communication),
        "recipient_digest" => digest,
        "recipient_count" => manifest.size
      }
      token = verifier.generate(payload, expires_in: PREVIEW_TTL, purpose: "communication-confirmation")
      result = { token:, counts: channel_counts(manifest),
        recipient_count: manifest.map { |row| row.fetch("user_id") }.uniq.size,
        candidate_count: candidates.count { |user_id, _| user_id != @actor.id },
        publication_group_count: publication ? publication.fetch("group_ids").size : 0,
        publication_member_count: publication ? publication.fetch("memberships").size : 0 }
    end
    result
  end

  def confirm!(communication:, token:, shop_sender_first_name: nil)
    pending_ids = []
    result = nil
    with_actor_session(communication:) do |shop|
      reference = Communication.find_by(id: communication.id, author_id: @actor.id)
      raise StalePreview unless reference
      data = verifier.verified(token.to_s, purpose: "communication-confirmation")
      signature_required = reference.scope_kind == "shop" && reference.target_kind == "groups" &&
        reference.category == "group_announcements" && @staff_access
      signature = MessageWorkflow.signature_for!(actor: @actor, shop:, required: signature_required,
        value: shop_sender_first_name)

      if reference.confirmed?
        raise StalePreview unless reference.shop_id == shop&.id
        communication = Communication.lock.find_by(id: reference.id, author_id: @actor.id)
        raise StalePreview unless communication&.confirmed? && communication.revision == reference.revision &&
          valid_confirmed_payload?(data, communication)
        raise StalePreview unless communication.confirmed_revision == data["revision"] &&
          communication.confirmed_recipients_digest == data["recipient_digest"]
        if signature_required
          messages = Message.joins(:conversation).where(author_id: @actor.id,
            idempotency_key: "communication:#{communication.id}:revision:#{communication.confirmed_revision}",
            conversations: { shop_id: shop.id, scope_kind: "group" })
          raise StalePreview unless messages.count == communication.target_ids.size &&
            messages.where.not(shop_sender_first_name: signature).none? &&
            messages.where(shop_sender_first_name: nil).none?
        end

        pending_ids = communication.communication_recipients.where(status: "pending").pluck(:id)
        result = communication
        next
      end
      raise StalePreview unless reference.draft?

      raise StalePreview unless reference.shop_id == shop&.id
      lock_targets!(shop, reference.target_kind, reference.target_ids, communication: reference,
        target_shop_id: reference.target_shop_id)
      lock_source!(reference)
      communication = Communication.lock.find_by(id: reference.id, author_id: @actor.id)
      raise StalePreview unless communication&.draft? && communication.revision == reference.revision &&
        valid_payload?(data, communication)
      ensure_source_current!(communication)
      candidates = audience_candidates(communication)
      manifest = recipient_manifest(communication, candidates:)
      publication = publication_context(communication, candidates)
      raise StalePreview unless manifest_digest([ manifest, publication, candidate_snapshot(candidates) ]) ==
        data["recipient_digest"] &&
        manifest.size == data["recipient_count"]
      raise InvalidAction if manifest.empty? && publication.nil?

      confirmed_at = Time.current
      communication.update!(status: "confirmed", confirmed_at:, confirmed_revision: communication.revision,
        confirmed_recipients_digest: data["recipient_digest"])
      publish_group_announcement!(communication, publication, signature) if publication
      create_platform_filter_targets!(communication, candidates) if
        Communication::PLATFORM_FILTER_TARGET_KINDS.include?(communication.target_kind)
      manifest.each do |entry|
        recipient = communication.communication_recipients.create!(
          user_id: entry.fetch("user_id"), shop_id: communication.shop_id,
          channel: entry.fetch("channel"), confirmed_revision: communication.revision,
          confirmed_preference_revision: entry.fetch("preference_revision")
        )
        entry.fetch("group_ids").each do |group_id|
          recipient.communication_recipient_groups.create!(group_id:, shop_id: communication.shop_id,
            membership_joined_at: Time.iso8601(entry.fetch("group_periods").fetch(group_id.to_s)))
        end
      end
      pending_ids = communication.communication_recipients.where(status: "pending").pluck(:id)
      result = communication
    end
    pending_ids.each { |id| CommunicationDeliveryJob.perform_later(id) }
    result
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, MessageWorkflow::InvalidAction
    raise InvalidAction
  end

  private
    def with_actor_session(scope_kind: nil, communication: nil)
      raise Pundit::NotAuthorizedError unless @actor&.id && Current.session&.user_id == @actor.id

      Communication.transaction do
        @actor.lock!("FOR NO KEY UPDATE")
        @session = Session.lock.find_by(id: Current.session.id, user_id: @actor.id)
        raise Pundit::NotAuthorizedError unless @actor.active? && @actor.email_verified? && @session&.resume!
        scope_kind ||= Communication.where(id: communication&.id, author_id: @actor.id).pick(:scope_kind)
        raise StalePreview unless scope_kind

        shop = authorize_scope!(scope_kind.to_s)
        ActsAsTenant.with_tenant(shop) { yield shop }
      end
    end

    def authorize_scope!(scope_kind)
      if scope_kind == "shop"
        access = ShopAccess.resolve(user: @actor)
        raise Pundit::NotAuthorizedError unless access

        shop = Shop.lock.find(access.shop.id)
        access = ShopAccess.resolve(user: @actor)
        raise Pundit::NotAuthorizedError unless access && access.shop.id == shop.id && shop.closed_at.nil? &&
          ((access.owner? && @actor.seller?) || (access.staff? && access.allows?("communications")))

        @staff_access = access.staff?
        shop
      elsif scope_kind == "platform"
        raise Pundit::NotAuthorizedError unless @actor.platform_admin? && @session.mfa_verified_at.present?

        nil
      else
        raise InvalidAction
      end
    end

    def normalize_ids(values, target_kind)
      max = target_kind.to_s == "groups" ? MAX_GROUP_TARGETS : MAX_PLATFORM_TARGETS
      ids = Array(values).reject(&:blank?).map do |value|
        text = value.to_s
        raise InvalidAction unless text.match?(/\A[1-9]\d{0,18}\z/)

        text.to_i
      end.uniq.sort
      raise InvalidAction if ids.size > max
      if Communication::PLATFORM_FILTER_TARGET_KINDS.include?(target_kind.to_s)
        raise InvalidAction if ids.any?
      else
        raise InvalidAction if ids.empty? && target_kind.to_s != "shop_followers"
      end
      raise InvalidAction unless Communication::TARGET_KINDS.include?(target_kind.to_s)

      ids
    end

    def normalize_target_shop_id(value, target_kind)
      if target_kind.to_s == "platform_shop_accounts"
        text = value.to_s
        raise InvalidAction unless text.match?(/\A[1-9]\d{0,18}\z/)

        text.to_i
      else
        raise InvalidAction if value.present?

        nil
      end
    end

    def lock_targets!(shop, target_kind, ids, communication: nil, target_shop_id: nil)
      case target_kind.to_s
      when "groups"
        raise InvalidAction unless shop

        ActsAsTenant.with_tenant(shop) do
          groups = Group.where(id: ids).order(:id).lock.to_a
          raise InvalidAction unless groups.size == ids.size &&
            groups.all? { |group| group.shop_id == shop.id && group.active? }
          if communication&.weekly_offer
            offer_group_ids = communication.weekly_offer.weekly_offer_targets.pluck(:group_id)
            raise InvalidAction unless ids.all? { |id| offer_group_ids.include?(id) }
          end
        end
      when "shop_followers"
        raise InvalidAction unless shop
      when "platform_users"
        users = User.where(id: ids).order(:id).to_a
        raise InvalidAction unless users.size == ids.size &&
          users.all? { |user| user.id != @actor.id && user.active? && user.email_verified? }
      when *Communication::PLATFORM_FILTER_TARGET_KINDS
        raise InvalidAction unless ids.empty?
        if target_kind.to_s == "platform_shop_accounts"
          selected_shop = ActsAsTenant.without_tenant do
            Shop.lock.find_by(id: target_shop_id, closed_at: nil)
          end
          raise InvalidAction unless selected_shop
        else
          raise InvalidAction if target_shop_id.present?
        end
      else
        raise InvalidAction
      end
    end

    def create_targets!(communication, ids)
      return if communication.target_kind == "shop_followers" ||
        Communication::PLATFORM_FILTER_TARGET_KINDS.include?(communication.target_kind)

      ids.each do |id|
        values = communication.target_kind == "groups" ?
          { group_id: id, shop_id: communication.shop_id } : { user_id: id }
        communication.communication_targets.create!(values)
      end
    end

    def draft_matches?(communication, scope_kind:, category:, target_kind:, normalized_ids:, normalized_shop_id:,
      subject:, body:)
      communication.draft? && communication.scope_kind == scope_kind &&
        communication.category == category && communication.target_kind == target_kind &&
        communication.target_ids == normalized_ids &&
        communication.target_shop_id == normalized_shop_id && communication.subject == subject &&
        communication.body == body
    end

    def audience_candidates(communication)
      candidates = case communication.target_kind
      when "groups" then group_candidates(communication)
      when "shop_followers" then follower_candidates(communication)
      when "platform_users" then platform_candidates(communication)
      when *Communication::PLATFORM_FILTER_TARGET_KINDS then platform_filter_candidates(communication)
      else {}
      end
      raise InvalidAction if Communication::PLATFORM_TARGET_KINDS.include?(communication.target_kind) &&
        candidates.size > MAX_PLATFORM_TARGETS

      candidates
    end

    def recipient_manifest(communication, candidates:)
      candidates.flat_map do |user_id, (user, group_ids)|
        next [] unless user.active? && user_id != @actor.id
        next [] if communication.target_kind == "groups" && !user.email_verified?

        %w[app email].filter_map do |channel|
          preference = NotificationPreference.find_by(user_id:, category: communication.category, channel:)
          next unless NotificationPreferences.enabled?(user:, category: communication.category, channel:)
          next if channel == "email" && user.alert_email_addresses.empty?

          { "user_id" => user_id, "channel" => channel, "group_ids" => group_ids.keys.sort,
            "group_periods" => group_ids.transform_keys(&:to_s).sort.to_h,
            "preference_revision" => preference&.revision || 0 }
        end
      end.sort_by { |entry| [ entry.fetch("user_id"), entry.fetch("channel"), entry.fetch("group_ids") ] }
    end

    def group_candidates(communication)
      candidates = Hash.new { |hash, key| hash[key] = [ nil, {} ] }
      ActsAsTenant.with_tenant(communication.shop) do
        GroupMembership.active.where(group_id: communication.communication_targets.select(:group_id))
          .includes(:user, :group).order(:user_id, :group_id).each do |membership|
            next unless membership.group.active? && membership.user&.active?

            candidates[membership.user_id][0] = membership.user
            candidates[membership.user_id][1][membership.group_id] = membership.joined_at.iso8601(6)
          end
      end
      candidates
    end

    def publication_context(communication, candidates)
      return unless communication.scope_kind == "shop" &&
        communication.target_kind == "groups" && communication.category == "group_announcements"

      {
        "group_ids" => communication.target_ids.sort,
        "memberships" => candidates.sort.map do |user_id, (_user, periods)|
          [ user_id, periods.sort.map { |group_id, joined_at| [ group_id, joined_at ] } ]
        end
      }
    end

    def publish_group_announcement!(communication, publication, signature)
      ActsAsTenant.with_tenant(communication.shop) do
        publication.fetch("group_ids").each do |group_id|
          group = Group.find(group_id)
          conversation = Conversation.find_by(group_id:)
          conversation ||= Conversation.create!(scope_kind: "group", shop: communication.shop,
            group:, created_by: @actor, subject: group.name)
          conversation.messages.create!(author: @actor, body: communication.body,
            shop_sender_first_name: signature,
            idempotency_key: "communication:#{communication.id}:revision:#{communication.confirmed_revision}",
            status: "published", published_at: communication.confirmed_at)
        end
      end
    end

    def follower_candidates(communication)
      candidates = {}
      ActsAsTenant.with_tenant(communication.shop) do
        ShopFollow.where(shop_id: communication.shop_id).includes(:user).order(:user_id).each do |follow|
          candidates[follow.user_id] = [ follow.user, {} ] if follow.user&.active?
        end
      end
      candidates
    end

    def platform_candidates(communication)
      User.where(id: communication.communication_targets.select(:user_id)).order(:id).each_with_object({}) do |user, candidates|
        candidates[user.id] = [ user, {} ] if user.active? && user.email_verified?
      end
    end

    def platform_filter_candidates(communication)
      target_ids = ActsAsTenant.without_tenant do
        case communication.target_kind
        when "platform_shop_responsibles"
          Shop.where(closed_at: nil).pluck(:user_id)
        when "platform_sellers"
          User.where(seller: true).pluck(:id)
        when "platform_customers"
          User.where(seller: false, platform_admin: false).pluck(:id)
        when "platform_shop_accounts"
          shop_id = communication.target_shop_id
          shop = Shop.find_by(id: shop_id, closed_at: nil)
          raise InvalidAction unless shop

          account_ids = [ shop.user_id ]
          account_ids.concat(ShopFollow.where(shop_id:).pluck(:user_id))
          account_ids.concat(Order.ongoing.where(shop_id:).where.not(user_id: nil).pluck(:user_id))
          account_ids.concat(GroupMembership.active.joins(:group)
            .where(shop_id:, groups: { status: "active" }).pluck(:user_id))
          professional_accesses = ProfessionalCustomerAccess.active.joins(:professional_customer)
            .where(shop_id:, professional_customers: { archived_at: nil })
            .where("professional_customer_accesses.can_order = TRUE OR " \
              "professional_customer_accesses.can_view_deliveries = TRUE OR " \
              "professional_customer_accesses.can_view_invoice_drafts = TRUE")
          account_ids.concat(professional_accesses.pluck(:user_id))
          account_ids
        when "platform_all_users"
          User.pluck(:id)
        else
          []
        end
      end
      users = User.where(id: target_ids.uniq, account_closed_at: nil, moderation_suspended_at: nil)
        .where.not(email_verified_at: nil).where.not(id: @actor.id).order(:id)
      users.each_with_object({}) { |user, candidates| candidates[user.id] = [ user, {} ] }
    end

    def create_platform_filter_targets!(communication, candidates)
      candidates.each_key do |user_id|
        communication.communication_targets.create!(user_id:)
      end
    end

    def candidate_snapshot(candidates)
      candidates.keys.sort
    end

    def channel_counts(manifest)
      manifest.group_by { |entry| entry.fetch("channel") }.transform_values(&:size)
    end

    def manifest_digest(manifest)
      Digest::SHA256.hexdigest(manifest.to_json)
    end

    def content_digest(communication)
      Digest::SHA256.hexdigest([
        communication.scope_kind, communication.shop_id, communication.author_id, communication.category,
        communication.subject, communication.body, communication.revision, communication.target_kind,
        communication.target_shop_id, target_context(communication), communication.weekly_offer_id,
        communication.weekly_offer&.revision
      ].to_json)
    end

    def target_context(communication)
      association = communication.target_kind == "groups" ? :group : :user
      targets = communication.communication_targets.includes(association).order(:id).map do |target|
        if target.group_id
          group = target.group
          [ "group", group.id, group.shop_id, group.name, group.status, group.revision ]
        else
          user = target.user
          [ "user", user.id, user.active?, user.email_verified? ]
        end
      end
      [ communication.target_ids, targets ]
    end

    def valid_payload?(data, communication)
      data.is_a?(Hash) && data["communication_id"] == communication.id &&
        data["actor_id"] == @actor.id && data["session_id"] == @session.id &&
        data["revision"] == communication.revision && data["content_digest"] == content_digest(communication)
    end

    def valid_confirmed_payload?(data, communication)
      data.is_a?(Hash) && data["communication_id"] == communication.id &&
        data["actor_id"] == @actor.id && data["session_id"] == @session.id &&
        data["revision"] == communication.revision &&
        data["recipient_digest"] == communication.confirmed_recipients_digest
    end

    def ensure_source_current!(communication)
      offer = communication.weekly_offer
      return unless offer
      raise StalePreview unless offer.published? && offer.shop_id == communication.shop_id &&
        communication.target_kind == "groups" && communication.category == "promotions" &&
        ActsAsTenant.with_tenant(communication.shop) do
          (communication.target_ids - offer.weekly_offer_targets.pluck(:group_id)).empty?
        end
    end

    def lock_source!(communication)
      return unless communication.weekly_offer_id

      ActsAsTenant.with_tenant(communication.shop) do
        raise StalePreview unless WeeklyOffer.lock.find_by(id: communication.weekly_offer_id,
          shop_id: communication.shop_id)
      end
    end

    def verifier
      Rails.application.message_verifier("communication-preview")
    end
end
