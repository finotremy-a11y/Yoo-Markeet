class CommunicationModeration
  class InvalidAction < StandardError; end

  def self.report!(actor:, message:, reason:)
    MessageReport.transaction do
      ConversationWorkflow.lock_actor!(actor, conversation: message.conversation)
      MessageWorkflow.lock_context!(message.conversation)
      message.lock!
      report = MessageReport.new(message:, reported_by: actor,
        reason: reason.to_s.strip)
      raise Pundit::NotAuthorizedError unless MessageReportPolicy.new(actor, report).create?

      existing = MessageReport.find_by(message:, reported_by: actor, status: "open")
      next existing if existing

      report.save!
      report
    end
  end

  def self.decide!(actor:, target:, action:, reason:, access_reason:)
    CommunicationModerationEvent.transaction do
      lock_users!(actor:, subject_id: target.id) if target.is_a?(User)
      authorize!(actor, access_reason:)
      reason = reason.to_s.strip
      raise InvalidAction if reason.blank? || reason.length > 500

      case target
      when User
        account_decision!(actor:, user: target, action:, reason:)
      when Group
        group_decision!(actor:, group: target, action:, reason:)
      when Message
        message_decision!(actor:, message: target, action:, reason:)
      when MessageReport
        report_decision!(actor:, report: target, action:, reason:)
      else
        raise InvalidAction
      end
    end
  rescue SecurityError
    raise Pundit::NotAuthorizedError
  end

  def self.review!(actor:, event:)
    ModerationReviewRequest.transaction do
      actor.lock!("FOR NO KEY UPDATE")
      session = Session.lock.find_by(id: Current.session&.id, user_id: actor.id)
      raise Pundit::NotAuthorizedError unless session&.resume! && actor.personal_history_access?

      event.lock!
      raise Pundit::NotAuthorizedError unless event.reviewable_by?(actor)

      existing = ModerationReviewRequest.find_by(communication_moderation_event: event, requested_by: actor)
      next existing if existing

      administrator = User.find_by(platform_admin: true, account_closed_at: nil, moderation_suspended_at: nil)
      raise InvalidAction unless administrator && administrator.id != actor.id

      conversation = Conversation.create!(scope_kind: "support", subject: I18n.t("communication_moderation.review_subject", id: event.id),
        created_by: actor)
      [ actor, administrator ].each { |user| conversation.conversation_participants.create!(user:, joined_at: Time.current) }
      review = ModerationReviewRequest.create!(communication_moderation_event: event, requested_by: actor, conversation:)
      # The case hold uses the existing legal/security hold registry; no new retention clock.
      [ event, conversation ].each do |record|
        RetentionHold.create!(record_type: record.class.name, record_id: record.id, placed_by: actor,
          reason: "moderation_review:#{review.id}", placed_at: Time.current)
      end
      review
    end
  end

  def self.close_review!(actor:, review:, outcome:, reason:, access_reason:)
    ModerationReviewRequest.transaction do
      event = review.communication_moderation_event
      lock_users!(actor:, subject_id: event.subject_user_id) if event.subject_user_id
      authorize!(actor, access_reason:)
      raise InvalidAction unless outcome.in?(%w[uphold_review grant_review]) && reason.to_s.strip.present?

      if event.subject_user_id
        event.subject_user.lock!("FOR NO KEY UPDATE")
      elsif event.group_id
        Shop.lock.find(event.shop_id)
        ActsAsTenant.with_tenant(event.shop) { event.group.lock! }
      elsif event.message_id
        MessageWorkflow.lock_context!(event.message.conversation)
      end
      event.lock!
      review.lock!
      next review if review.closed_at

      grant_review!(actor:, event:, reason:, access_reason:) if outcome == "grant_review"
      target = event.subject_user || event.message || event.message_report ||
        ActsAsTenant.with_tenant(event.shop) { event.group }
      decision = record!(actor:, target:, action: outcome, reason: reason.to_s.strip,
        changeset: { "review_request_id" => review.id }, closed_at: Time.current)
      review.update!(closed_at: Time.current)
      review.conversation.update!(status: "closed", closed_at: Time.current)
      # Release only the holds created for this review; independent disputes still block purges.
      [ event, review.conversation ].each do |record|
        RetentionHold.active.where(record_type: record.class.name, record_id: record.id,
          reason: "moderation_review:#{review.id}")
          .update_all(released_at: Time.current)
      end
      notify!(decision)
      review
    end
  rescue SecurityError
    raise Pundit::NotAuthorizedError
  end

  def self.authorize!(actor, access_reason:)
    RetentionHold.authorize!(actor, lock: true)
    raise Pundit::NotAuthorizedError if access_reason.to_s.strip.blank? || access_reason.to_s.length > 500
  end

  def self.lock_users!(actor:, subject_id:)
    User.where(id: [ actor&.id, subject_id ].compact.uniq.sort).order(:id).lock("FOR NO KEY UPDATE").load
  end

  def self.account_decision!(actor:, user:, action:, reason:)
    raise InvalidAction unless action.in?(%w[suspend_account reactivate_account])

    user.lock!("FOR NO KEY UPDATE")
    raise InvalidAction if user.platform_admin? || !user.personal_history_access?
    suspend = action == "suspend_account"
    raise InvalidAction if suspend == user.moderation_suspended?

    previous = user.moderation_suspended?
    event = record!(actor:, target: user, action:, reason:, changeset: { "suspended" => [ previous, suspend ] },
      closed_at: suspend ? nil : Time.current)
    user.update!(moderation_suspended_at: suspend ? Time.current : nil, moderation_decision_id: event.id)
    user.sessions.delete_all
    if suspend
      shop_ids = Communication.where(author: user, scope_kind: "shop", status: "confirmed")
        .where.not(shop_id: nil).distinct.order(:shop_id).pluck(:shop_id)
      Shop.where(id: shop_ids).order(:id).lock.each do |shop|
        CommunicationDeliveryControl.pause_for!(shop:, author: user, reason: "account_suspended", actor:)
      end
      messages = Message.where(author: user)
      messages.where(status: %w[pending_scan awaiting_text_confirmation attachment_failed]).update_all(status: "hidden")
      MessageNotification.where(status: %w[pending failed]).where(recipient_id: user.id)
        .or(MessageNotification.where(status: %w[pending failed], message_id: messages.select(:id)))
        .update_all(status: "suppressed")
      CommunicationRecipient.where(user_id: user.id, status: "pending")
        .or(CommunicationRecipient.where(status: "pending",
          communication_id: Communication.where(author: user, scope_kind: "platform").select(:id)))
        .update_all(status: "suppressed", suppression_reason: "account_suspended")
    else
      CommunicationModerationEvent.where(subject_user: user, action: "suspend_account", closed_at: nil).update_all(closed_at: Time.current)
    end
    notify!(event)
    event
  end

  def self.group_decision!(actor:, group:, action:, reason:)
    raise InvalidAction unless action.in?(%w[suspend_group reactivate_group])

    shop = Shop.lock.find(group.shop_id)
    ActsAsTenant.with_tenant(shop) do
      group.lock!
      previous = group.status
      if action == "suspend_group"
        raise InvalidAction unless previous.in?(%w[forming active])

        group.update!(status: "suspended", moderation_previous_status: previous, suspended_at: Time.current,
          suspension_reason: reason, revision: group.revision + 1)
        messages = Message.where(conversation_id: Conversation.where(group_id: group.id).select(:id))
        messages.where(status: %w[pending_scan awaiting_text_confirmation attachment_failed]).update_all(status: "hidden")
        MessageNotification.where(message_id: messages.select(:id), status: %w[pending failed]).update_all(status: "suppressed")
        recipient_ids = CommunicationRecipientGroup.where(group_id: group.id).select(:communication_recipient_id)
        CommunicationRecipient.where(id: recipient_ids, status: "pending")
          .update_all(status: "suppressed", suppression_reason: "group_suspended")
      else
        raise InvalidAction unless previous == "suspended" && group.moderation_previous_status.in?(%w[forming active])
        if group.moderation_previous_status == "active"
          primary = group.group_memberships.find_by(role: "primary", status: "active")
          accepted = primary && primary.user.active? && primary.user.email_verified? &&
            group.group_events.where(actor_id: primary.user_id, event_type: "invitation_accepted")
              .where("event_data -> 'membership_role' ->> 1 = ?", "primary").exists?
          raise InvalidAction unless accepted
        end
        group.update!(status: group.moderation_previous_status, moderation_previous_status: nil,
          suspended_at: nil, suspension_reason: nil, revision: group.revision + 1)
        CommunicationModerationEvent.where(group:, action: "suspend_group", closed_at: nil).update_all(closed_at: Time.current)
      end
      event = record!(actor:, target: group, action:, reason:, changeset: { "status" => [ previous, group.status ] },
        closed_at: action == "suspend_group" ? nil : Time.current)
      notify!(event)
      event
    end
  end

  def self.message_decision!(actor:, message:, action:, reason:)
    raise InvalidAction unless action == "hide_message"

    MessageWorkflow.lock_context!(message.conversation)
    message.lock!
    raise InvalidAction unless message.status.in?(%w[published pending_scan awaiting_text_confirmation attachment_failed])

    previous = message.status
    message.update!(status: "hidden")
    MessageNotification.where(message:, status: %w[pending failed]).update_all(status: "suppressed")
    event = record!(actor:, target: message, action:, reason:, changeset: { "status" => [ previous, "hidden" ] }, closed_at: Time.current)
    MessageReport.where(message:, status: "open").update_all(status: "actioned", closed_at: Time.current)
    notify!(event)
    event
  end

  def self.report_decision!(actor:, report:, action:, reason:)
    raise InvalidAction unless action.in?(%w[dismiss_report hide_message])

    MessageWorkflow.lock_context!(report.message.conversation)
    report.lock!
    raise InvalidAction unless report.status == "open"

    if action == "hide_message"
      message_decision!(actor:, message: report.message, action:, reason:)
      report.reload
    else
      report.update!(status: "dismissed", closed_at: Time.current)
    end
    event = record!(actor:, target: report, action: action == "hide_message" ? "resolve_report" : "dismiss_report", reason:,
      changeset: { "outcome" => report.status }, closed_at: Time.current)
    notify!(event)
    event
  end

  def self.record!(actor:, target:, action:, reason:, changeset:, closed_at:)
    key = case target
    when User then :subject_user
    when Group then :group
    when Message then :message
    when MessageReport then :message_report
    else raise InvalidAction
    end
    PlatformAdminAccessLog.record_access!(actor:, subject: target, reason:)
    CommunicationModerationEvent.create!({ key => target }.merge(actor:, action:, reason:, changeset:,
      occurred_at: Time.current, closed_at:))
  end

  def self.grant_review!(actor:, event:, reason:, access_reason:)
    case event.action
    when "suspend_account"
      raise InvalidAction unless event.subject_user.moderation_suspended? && event.subject_user.moderation_decision_id == event.id

      account_decision!(actor:, user: event.subject_user, action: "reactivate_account", reason:)
    when "suspend_group"
      group = ActsAsTenant.with_tenant(event.shop) { event.group }
      raise InvalidAction unless CommunicationModerationEvent.where(group:, action: "suspend_group").maximum(:id) == event.id

      group_decision!(actor:, group:, action: "reactivate_group", reason:)
    else
      raise InvalidAction
    end
  end

  def self.notify!(event)
    User.where(id: event.affected_user_ids).find_each do |user|
      PersonalNotification.record!(user:, kind: :moderation_decision, source_key: "moderation_event:#{event.id}")
      ModerationNotice.create_or_find_by!(communication_moderation_event: event, recipient: user)
    end
  end

  private_class_method :account_decision!, :group_decision!, :message_decision!, :report_decision!, :record!, :notify!, :grant_review!, :lock_users!
end
