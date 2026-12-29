require "date"
require "time"
require "tzinfo"

class BillingB2bFreshProducePayment
  # Callers must verify the proof and hold its locks before supplying these values.
  class Invalid < ArgumentError
    attr_reader :code

    def initialize(code)
      @code = code
      super(code.to_s)
    end
  end

  Result = Data.define(:issued_at, :issued_on, :due_on, :payable_on_receipt, :deadlines, :late_approval, :accounting_notice)

  def self.call(deliveries:, issued_at:, fiscal_year:, late_approval:, actor_id:)
    raise Invalid.new(:invalid_issuance_time) unless issued_at.is_a?(Time)
    raise Invalid.new(:invalid_actor) unless actor_id.is_a?(Integer) && actor_id.positive?

    result = preview(deliveries:, issued_at:, fiscal_year:)
    legal_overdue = result.deadlines.any? { |deadline| Date.iso8601(deadline.fetch("legal_due_on")) < result.issued_on }
    approval = approval!(late_approval, overdue: result.payable_on_receipt, legal_overdue:, actor_id:, issued_at:)
    result.with(late_approval: approval)
  end

  def self.preview(deliveries:, issued_at:, fiscal_year:)
    raise Invalid.new(:invalid_issuance_time) unless issued_at.is_a?(Time)
    raise Invalid.new(:invalid_deliveries) unless deliveries.is_a?(Array) && deliveries.any?

    zone = TZInfo::Timezone.get("Europe/Paris")
    issued_on = zone.utc_to_local(issued_at.getutc).to_date
    year_start = fiscal_year_start!(fiscal_year, issued_on:)
    entries = deliveries.map do |delivery|
      delivery!(delivery, zone:, issued_at:)
    end
    result = BillingFreshProduceDueDate.call(deliveries: entries.map { |entry| entry.fetch(:calculation) })
    overdue = result.due_on < issued_on
    deadlines = result.deadlines.zip(entries).map do |deadline, entry|
      {
        "note_id" => deadline.note_id,
        "delivered_on" => deadline.delivered_on.iso8601,
        "legal_due_on" => deadline.legal_due_on.iso8601,
        "contract_kind" => entry.fetch(:contract_kind),
        "contract_due_on" => deadline.contract_due_on == :none ? nil : deadline.contract_due_on.iso8601,
        "initial_due_on" => deadline.due_on.iso8601,
        "delivery_zone" => "Europe/Paris",
        "delivery_territory" => "metropolitan_france",
        "location_reference" => entry.fetch(:location_reference),
        "eligibility_reference" => entry.fetch(:eligibility_reference),
        "contract_reference" => entry.fetch(:contract_reference)
      }.freeze
    end.freeze
    notice = {
      "fiscal_year_start_on" => year_start.iso8601,
      "fiscal_year_reference" => fiscal_year.fetch(:reference).dup.freeze,
      "prior_exercise_note_ids" => result.deadlines.select { |deadline| deadline.delivered_on < year_start }.map(&:note_id).freeze
    }.freeze
    Result.new(issued_at: issued_at.iso8601(6).freeze, issued_on:, due_on: overdue ? issued_on : result.due_on, payable_on_receipt: overdue,
      deadlines:, late_approval: nil, accounting_notice: notice)
  rescue BillingFreshProduceDueDate::Invalid => error
    raise Invalid.new(error.code), cause: error
  end

  def self.delivery!(entry, zone:, issued_at:)
    unless keys?(entry, %i[actual_at actual_offset_seconds contract eligibility location note_id])
      raise Invalid.new(:invalid_delivery)
    end
    instant = entry[:actual_at]
    unless instant.is_a?(Time) && instant <= issued_at && entry[:actual_offset_seconds].is_a?(Integer)
      raise Invalid.new(:invalid_delivery_time)
    end
    local = zone.utc_to_local(instant.getutc)
    raise Invalid.new(:unverified_delivery_zone) unless local.utc_offset == entry[:actual_offset_seconds]

    location = entry[:location]
    unless keys?(location, %i[confirmed reference territory zone]) && location[:territory] == "metropolitan_france" &&
        location[:zone] == "Europe/Paris" && location[:confirmed] == true && reference?(location[:reference])
      raise Invalid.new(:unverified_delivery_zone)
    end
    eligibility = entry[:eligibility]
    unless keys?(eligibility, %i[confirmed reference]) &&
        eligibility[:confirmed] == true && reference?(eligibility[:reference])
      raise Invalid.new(:unverified_eligibility)
    end
    contract = entry[:contract]
    unless keys?(contract, %i[confirmed due_on kind reference]) &&
        contract[:confirmed] == true && reference?(contract[:reference])
      raise Invalid.new(:unknown_contract_due_date)
    end
    contract_due_on = case contract[:kind]
    when "none"
      :none if contract[:due_on].nil?
    when "date"
      contract[:due_on] if contract[:due_on].instance_of?(Date)
    end
    raise Invalid.new(:unknown_contract_due_date) unless contract_due_on

    {
      calculation: { note_id: entry[:note_id], delivered_on: local.to_date, contract_due_on: },
      location_reference: location[:reference].dup.freeze,
      eligibility_reference: eligibility[:reference].dup.freeze,
      contract_kind: contract[:kind].dup.freeze,
      contract_reference: contract[:reference].dup.freeze
    }
  end
  private_class_method :delivery!

  def self.fiscal_year_start!(fiscal_year, issued_on:)
    unless keys?(fiscal_year, %i[confirmed reference starts_on]) &&
        fiscal_year[:confirmed] == true && reference?(fiscal_year[:reference]) &&
        fiscal_year[:starts_on].instance_of?(Date) && fiscal_year[:starts_on] <= issued_on
      raise Invalid.new(:unknown_fiscal_year)
    end
    fiscal_year[:starts_on]
  end
  private_class_method :fiscal_year_start!

  def self.approval!(value, overdue:, legal_overdue:, actor_id:, issued_at:)
    unless overdue
      raise Invalid.new(:unexpected_late_approval) unless value.nil?
      return nil
    end
    unless keys?(value, %i[confirmed reason]) &&
        value[:confirmed] == true && reference?(value[:reason])
      raise Invalid.new(legal_overdue ? :legal_deadline_approval_required : :contractual_deadline_approval_required)
    end
    { "reason" => value[:reason].dup.freeze, "confirmed_by_id" => actor_id,
      "confirmed_at" => issued_at.iso8601(6) }.freeze
  end
  private_class_method :approval!

  def self.reference?(value)
    value.is_a?(String) && value.valid_encoding? && value.length <= 200 && !value.strip.empty?
  end
  private_class_method :reference?

  def self.keys?(value, expected)
    value.is_a?(Hash) && value.size == expected.size && (value.keys - expected).empty?
  end
  private_class_method :keys?
end
