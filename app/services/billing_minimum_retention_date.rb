require "date"

class BillingMinimumRetentionDate
  Result = Data.define(:status, :minimum_retention_until, :purge_authorization)

  def self.call(confirmed_closed_on:)
    if confirmed_closed_on.nil?
      return Result.new(status: :unknown_closure, minimum_retention_until: nil, purge_authorization: :not_authorized)
    end

    raise ArgumentError, "A confirmed closure date is required" unless confirmed_closed_on.instance_of?(Date)

    Result.new(
      status: :known,
      minimum_retention_until: confirmed_closed_on >> 120,
      purge_authorization: :not_evaluated
    )
  end

  # The caller must establish that all linked pieces are included.
  def self.for_linked_closures(confirmed_closures:)
    raise ArgumentError, "At least one closure is required" unless confirmed_closures.is_a?(Array) && confirmed_closures.any?

    results = confirmed_closures.map { |date| call(confirmed_closed_on: date) }
    results.find { |result| result.status == :unknown_closure } ||
      results.max_by(&:minimum_retention_until)
  end
end
