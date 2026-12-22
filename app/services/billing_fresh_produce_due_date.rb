require "date"

class BillingFreshProduceDueDate
  Deadline = Data.define(:note_id, :delivered_on, :legal_due_on, :contract_due_on, :due_on)
  Result = Data.define(:due_on, :deadlines)

  class Invalid < ArgumentError
    attr_reader :code, :index

    def initialize(code, index = nil)
      @code = code
      @index = index
      super("Invalid fresh produce deadline: #{code}#{index.nil? ? '' : " (entry #{index})"}")
    end
  end

  def self.call(deliveries:)
    raise Invalid.new(:missing_deliveries) unless deliveries.is_a?(Array) && !deliveries.empty?

    note_ids = []
    month = nil
    deadlines = deliveries.map.with_index do |entry, index|
      raise Invalid.new(:invalid_delivery, index) unless entry.is_a?(Hash)

      note_id = entry[:note_id]
      raise Invalid.new(:invalid_note_id, index) unless note_id.is_a?(Integer) && note_id.positive?
      raise Invalid.new(:duplicate_note, index) if note_ids.include?(note_id)
      note_ids << note_id

      delivered_on = entry[:delivered_on]
      raise Invalid.new(:invalid_delivery_date, index) unless delivered_on.instance_of?(Date)
      current_month = [ delivered_on.year, delivered_on.month ]
      month ||= current_month
      raise Invalid.new(:different_month, index) unless current_month == month

      contract_due_on = entry[:contract_due_on]
      unless contract_due_on == :none || contract_due_on.instance_of?(Date)
        raise Invalid.new(:unknown_contract_due_date, index)
      end

      decade_end = if delivered_on.day <= 10
        Date.new(delivered_on.year, delivered_on.month, 10)
      elsif delivered_on.day <= 20
        Date.new(delivered_on.year, delivered_on.month, 20)
      else
        Date.new(delivered_on.year, delivered_on.month, -1)
      end
      legal_due_on = decade_end + 30
      due_on = contract_due_on == :none ? legal_due_on : [ legal_due_on, contract_due_on ].min
      Deadline.new(note_id:, delivered_on:, legal_due_on:, contract_due_on:, due_on:)
    end

    Result.new(due_on: deadlines.map(&:due_on).min, deadlines: deadlines.freeze)
  end
end
