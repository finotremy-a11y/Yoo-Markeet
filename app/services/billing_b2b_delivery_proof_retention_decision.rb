require "date"

class BillingB2bDeliveryProofRetentionDecision
  Result = Data.define(:status, :order_retention_until, :invoice_retention_until)
  TRANSITIONS = {
    "delivered" => [ "deliver", %w[ready in_delivery] ],
    "cancelled" => [ "accept_cancellation", %w[submitted accepted preparing ready in_delivery] ]
  }.freeze

  def self.invoice_state(link_document_ids:, marker_present:, marker_document_id:)
    return :unknown unless link_document_ids.is_a?(Array) && [ true, false ].include?(marker_present)
    return :none if link_document_ids.empty? && !marker_present && marker_document_id.nil?
    return :unknown unless marker_present && link_document_ids.one? &&
      link_document_ids.first.is_a?(Integer) && link_document_ids.first.positive? &&
      marker_document_id == link_document_ids.first

    :issued
  end

  def self.call(order_status:, terminal_events:, note_event_id:, anonymized_at:, invoice_state:, invoice_until:,
    held:, contested:, at:, today:)
    raise ArgumentError unless at.is_a?(Time) && today.instance_of?(Date)
    return result(:unknown) unless [ true, false ].include?(held) && [ true, false ].include?(contested)
    return result(:held_and_contested) if held && contested
    return result(:held) if held
    return result(:contested) if contested

    transition = TRANSITIONS[order_status]
    return result(:unknown) unless transition && terminal_events.is_a?(Array) && terminal_events.one?

    event = terminal_events.first
    return result(:unknown) unless event.is_a?(Hash) && event[:action] == transition.first &&
      transition.last.include?(event[:from_status]) && event[:to_status] == order_status &&
      event[:occurred_at].is_a?(Time) && event[:occurred_at] <= at
    return result(:unknown) if order_status == "delivered" &&
      (!event[:id].is_a?(Integer) || !event[:id].positive? || event[:id] != note_event_id)
    return result(:unknown) unless anonymized_at.nil? ||
      (anonymized_at.is_a?(Time) && anonymized_at >= event[:occurred_at] && anonymized_at <= at)

    order_until = (event[:occurred_at].getutc.to_datetime >> 60).to_time.utc
    return result(:unknown) unless (invoice_state == :none && invoice_until.nil?) ||
      (invoice_state == :issued && invoice_until.instance_of?(Date))

    due = at >= order_until && (invoice_until.nil? || today >= invoice_until)
    Result.new(status: due ? :review_required : :retain, order_retention_until: order_until,
      invoice_retention_until: invoice_until)
  end

  def self.result(status)
    Result.new(status:, order_retention_until: nil, invoice_retention_until: nil)
  end
  private_class_method :result
end
