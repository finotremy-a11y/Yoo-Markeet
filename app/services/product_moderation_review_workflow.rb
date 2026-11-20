class ProductModerationReviewWorkflow
  ZONE = "Europe/Paris"
  OUTCOMES = %w[maintain modify lift].freeze

  def self.submit!(product:, actor:, statement:)
    tenant!(product.shop_id)
    product.with_lock do
      seller!(actor, product.shop)
      raise ArgumentError, "Product is not suspended" unless product.moderation_status == "suspended"

      suspension = product.moderation_events.order(id: :desc).first
      raise ArgumentError, "Missing current suspension" unless suspension&.measure == "suspended"
      raise ArgumentError, "An open review already exists" if ProductModerationReview.where(product: product).where.not(status: %w[decided superseded]).exists?

      now = Time.current
      date = local_date(now)
      review = ProductModerationReview.create!(
        shop: product.shop, product: product, product_moderation_event: suspension, seller: product.shop.user,
        reference: SecureRandom.uuid, statement: statement.to_s.strip,
        acknowledgement_due_on: FrenchBusinessDays.add(date, 2), decision_due_on: FrenchBusinessDays.add(date, 10)
      )
      record!(review, actor, "submitted", now)
      review
    end
  end

  def self.find_for!(reference:, actor:)
    review = ProductModerationReview.find_by!(reference: reference)
    authorize_read!(actor, review)
    review
  end

  def self.queue(actor:)
    shop = ActsAsTenant.current_tenant
    tenant!(shop&.id)
    admin!(actor, shop)
    ProductModerationReview.where.not(status: %w[decided superseded]).order(urgent: :desc, decision_due_on: :asc, id: :asc)
  end

  def self.acknowledge!(review:, actor:, &notify)
    change!(review, actor, :admin) do |locked, now|
      raise ArgumentError, "Already acknowledged" if locked.acknowledged_at?
      raise ArgumentError, "Notification delivery is required" unless notify

      notify.call(locked)
      now = Time.current
      locked.begin_review if locked.received?
      locked.update!(acknowledged_at: now)
      record!(locked, actor, "acknowledged", now)
    end
  end

  def self.acknowledge_delivery!(review:)
    tenant!(review.shop_id)
    review.product.with_lock do
      review.lock!
      return if review.acknowledged_at?

      now = Time.current
      review.begin_review if review.received?
      review.update!(acknowledged_at: now)
      record!(review, nil, "acknowledged", now)
    end
  end

  def self.request_information!(review:, actor:, message:)
    change!(review, actor, :admin) do |locked, now|
      text = required_text!(message)
      locked.request_information
      locked.update!(information_requested_at: now)
      record!(locked, actor, "information_requested", now, message: text)
    end
  end

  def self.provide_information!(review:, actor:, message:)
    change!(review, actor, :seller) do |locked, now|
      text = required_text!(message)
      raise ArgumentError, "Not waiting for information" unless locked.waiting_for_information?

      start_date = local_date(locked.information_requested_at)
      end_date = local_date(now)
      raise ArgumentError, "Clock moved backwards" if end_date < start_date
      paused_days = if start_date <= locked.decision_due_on
        (start_date.next_day..end_date).count { |day| FrenchBusinessDays.business_day?(day) }
      else
        0
      end
      locked.provide_information
      locked.update!(decision_due_on: FrenchBusinessDays.add(locked.decision_due_on, paused_days), information_requested_at: nil)
      record!(locked, actor, "information_provided", now, message: text)
    end
  end

  def self.prioritize!(review:, actor:, urgent:, reason:)
    change!(review, actor, :admin) do |locked, now|
      raise ArgumentError, "urgent must be a boolean" unless [ true, false ].include?(urgent)
      text = required_text!(reason)
      locked.update!(urgent: urgent)
      record!(locked, actor, "priority_changed", now, message: text, outcome: urgent ? "urgent" : "normal")
    end
  end

  def self.extend_deadline!(review:, actor:, new_deadline:, reason:, &notify)
    raise ArgumentError, "Notification delivery is required" unless notify

    change!(review, actor, :admin) do |locked, now|
      text = required_text!(reason)
      raise ArgumentError, "Deadline is paused" if locked.waiting_for_information?
      raise ArgumentError, "Deadline already expired" if local_date(now) > locked.decision_due_on
      unless new_deadline.instance_of?(Date) && new_deadline > locked.decision_due_on && FrenchBusinessDays.business_day?(new_deadline)
        raise ArgumentError, "Invalid new deadline"
      end
      previous_deadline = locked.decision_due_on
      event = record!(locked, actor, "deadline_extended", now, message: text, deadline_on: new_deadline)
      notify.call(locked, event)
      raise ArgumentError, "Notification was delivered after the deadline" if local_date(Time.current) > previous_deadline

      locked.update!(decision_due_on: new_deadline)
      record!(locked, actor, "deadline_notification_delivered", Time.current, deadline_on: new_deadline)
    end
  end

  def self.decide!(review:, actor:, outcome:, reason:, corrections: nil)
    change!(review, actor, :admin) do |locked, now|
      raise ArgumentError, "Acknowledge first" unless locked.acknowledged_at?
      raise ArgumentError, "Attachments are still being scanned" if locked.attachments.where(scan_status: "pending").exists?
      raise ArgumentError, "Invalid outcome" unless OUTCOMES.include?(outcome)
      text = required_text!(reason)
      correction_text = outcome == "lift" ? nil : required_text!(corrections)
      product = locked.product
      unless product.moderation_status == "suspended" && product.moderation_events.order(id: :desc).first&.id == locked.product_moderation_event_id
        raise ArgumentError, "Suspension has changed"
      end
      locked.finish_review
      ProductModerationResolution.create!(
        shop: locked.shop, product: product, product_moderation_review: locked,
        product_moderation_event: locked.product_moderation_event, actor: actor,
        category: locked.product_moderation_event.category, outcome: outcome, reason: text,
        corrections: correction_text, decided_at: now
      )
      if outcome == "modify"
        locked.product_moderation_event.update!(closed_at: now)
        product.moderation_events.create!(
          shop: product.shop, actor: actor, measure: "correction_requested",
          category: locked.product_moderation_event.category, reason: text, corrections: correction_text
        )
        product.update!(moderation_status: "correction_requested")
      elsif outcome == "lift"
        locked.product_moderation_event.update!(closed_at: now)
        product.update!(moderation_status: "none")
      end
      locked.update!(decided_at: now, closed_at: now)
      record!(locked, actor, "decided", now, message: text, outcome: outcome)
      record!(locked, actor, "decision_corrections", now, message: correction_text) if correction_text
    end
  end

  def self.supersede!(review:, actor:, reason:)
    change!(review, actor, :admin) do |locked, now|
      product = locked.product
      if product.moderation_status == "suspended" && product.moderation_events.order(id: :desc).first&.id == locked.product_moderation_event_id
        raise ArgumentError, "Suspension has not changed"
      end
      text = required_text!(reason)
      locked.supersede
      locked.update!(information_requested_at: nil, closed_at: now)
      record!(locked, actor, "superseded", now, message: text)
    end
  end

  def self.change!(review, actor, role)
    tenant!(review.shop_id)
    review.product.with_lock do
      review.lock!
      role == :admin ? admin!(actor, review.shop) : seller!(actor, review.shop)
      raise Pundit::NotAuthorizedError if role == :seller && review.seller_id != review.shop.user_id
      raise ArgumentError, "Review is closed" if review.decided? || review.superseded?
      yield review, Time.current
      review
    end
  end
  private_class_method :change!

  def self.record!(review, actor, type, now, **attributes)
    review.events.create!(shop: review.shop, actor: actor, event_type: type, occurred_at: now, **attributes)
  end
  private_class_method :record!

  def self.required_text!(value)
    text = value.to_s.strip
    raise ArgumentError, "Text is required and limited to 2000 characters" if text.empty? || text.length > 2000
    text
  end
  private_class_method :required_text!

  def self.local_date(time)
    time.in_time_zone(ZONE).to_date
  end
  private_class_method :local_date

  def self.tenant!(shop_id)
    raise Pundit::NotAuthorizedError unless shop_id && ActsAsTenant.current_tenant&.id == shop_id
  end
  private_class_method :tenant!

  # The shop owner, or a collaborator holding `catalog` in this shop (bloc 13). The review stays addressed
  # to the owner (`seller_id`); the events record the collaborator who acted.
  def self.seller!(actor, shop)
    actor, = current_actor!(actor)
    shop = Shop.find(shop.id)
    owner = actor.seller? && shop.user_id == actor.id && shop.closed_at.nil?
    unless owner || ShopAccess.staff_allows?(user: actor, shop:, permission: :catalog)
      raise Pundit::NotAuthorizedError
    end
  end
  private_class_method :seller!

  def self.admin!(actor, shop)
    actor, session = current_actor!(actor)
    unless actor.platform_admin? && session.mfa_verified_at.present? && shop.user_id != actor.id
      raise Pundit::NotAuthorizedError
    end
  end
  private_class_method :admin!

  def self.current_actor!(actor)
    session = Session.includes(:user).find_by(id: Current.session&.id)
    raise Pundit::NotAuthorizedError unless actor && session && session.user_id == actor.id && session.user.active?

    now = Time.current
    if session.user.platform_admin?
      last_activity = session.last_activity_at || session.created_at
      if session.created_at <= now - Session::ADMIN_MAX_AGE || last_activity <= now - Session::ADMIN_IDLE_TIMEOUT
        raise Pundit::NotAuthorizedError
      end
    elsif session.created_at <= now - Session::ORDINARY_MAX_AGE
      raise Pundit::NotAuthorizedError
    end
    [ session.user, session ]
  end
  private_class_method :current_actor!

  def self.authorize_read!(actor, review)
    tenant!(review.shop_id)
    if actor&.id == review.shop.user_id
      seller!(actor, review.shop)
      raise Pundit::NotAuthorizedError unless review.seller_id == actor.id
    elsif actor&.platform_admin?
      admin!(actor, review.shop)
    else
      seller!(actor, review.shop)
    end
  end
  private_class_method :authorize_read!
end
