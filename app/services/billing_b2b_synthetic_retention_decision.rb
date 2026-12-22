require "date"
require_relative "billing_minimum_retention_date"

class BillingB2bSyntheticRetentionDecision
  Result = Data.define(:status, :minimum_retention_until)

  def self.call(held:, confirmed_closures:, today:)
    raise ArgumentError unless [ true, false ].include?(held) && today.instance_of?(Date)
    return Result.new(status: :held, minimum_retention_until: nil) if held
    return Result.new(status: :unknown, minimum_retention_until: nil) unless
      confirmed_closures.is_a?(Array) && confirmed_closures.any? &&
      confirmed_closures.all? { |date| date.instance_of?(Date) }

    date = BillingMinimumRetentionDate.for_linked_closures(confirmed_closures:).minimum_retention_until
    Result.new(status: today < date ? :retain : :review_due, minimum_retention_until: date)
  end
end
