# Central read access to config/retention.yml (MATRICE_CONSERVATION.md).
class RetentionPolicy
  Rule = Data.define(:category, :matrix_line, :duration_months, :status, :deferred_to_block) do
    def active? = status == "active"

    def cutoff(at)
      raise ArgumentError, "#{category} has no month-based duration" unless duration_months

      at - duration_months.months
    end
  end

  class << self
    def rules
      @rules ||= Rails.application.config_for(:retention).to_h.map do |category, attributes|
        Rule.new(
          category: category.to_s,
          matrix_line: attributes.fetch(:matrix_line),
          duration_months: attributes[:duration_months],
          status: attributes.fetch(:status),
          deferred_to_block: attributes[:deferred_to_block]
        )
      end.freeze
    end

    def for(category)
      rules.find { |rule| rule.category == category.to_s } || raise(KeyError, "Unknown retention category: #{category}")
    end

    def active
      rules.select(&:active?)
    end
  end
end
