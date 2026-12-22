module BillingB2bDeliveryProofHistory
  class Invalid < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super(code.to_s)
    end
  end

  CONTEST_REASONS = %w[dispute return missing_signature quantity_mismatch other].freeze

  def self.validate!(proof:, history:)
    valid = history.all? do |event|
      event.shop_id == proof.shop_id && event.order_id == proof.order_id &&
        event.delivery_note_id == proof.delivery_note_id && event.proof_id == proof.id &&
        case event.action
        when "view" then event.event_method == "private_view_test" && event.review_event_id.nil? && event.reason.nil?
        when "verify" then event.event_method == "human_visual_test" && event.review_event_id && event.reason.nil?
        when "contest" then event.event_method == "human_report_test" && event.review_event_id.nil? &&
          CONTEST_REASONS.include?(event.reason)
        else false
        end
    end
    raise Invalid.new(:unknown_event) unless valid
    raise Invalid.new(:contested) if history.any? { |event| event.action == "contest" }

    reviews = history.select { |event| event.action == "verify" }
    raise Invalid.new(:review_missing) unless reviews.one?
    review = reviews.first
    view = history.find { |event| event.id == review.review_event_id }
    unless view && view.action == "view" && view.actor_id == review.actor_id && view.id < review.id
      raise Invalid.new(:invalid_review)
    end
    true
  end
end
