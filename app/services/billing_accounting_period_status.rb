class BillingAccountingPeriodStatus
  Result = Data.define(:status, :accounting_deadline)

  def self.for_document(document)
    raise ArgumentError, "A persisted billing document is required" unless document.is_a?(BillingDocument) && document.persisted?
    raise SecurityError, "A shop is required" unless ActsAsTenant.current_tenant

    document = BillingDocument.find(document.id)
    return Result.new(status: :missing_issue_date, accounting_deadline: nil) unless document.issued_on

    periods = ActsAsTenant.without_tenant do
      BillingAccountingPeriod.where(billing_issuer_id: document.billing_issuer_id)
        .where("starts_on <= ?", document.issued_on).to_a
    end
    for_periods(issued_on: document.issued_on, periods:)
  end

  def self.for_periods(issued_on:, periods:)
    return Result.new(status: :missing_issue_date, accounting_deadline: nil) unless issued_on

    periods = periods.select { |period| period.starts_on <= issued_on }
    return Result.new(status: :unknown_closure, accounting_deadline: nil) if periods.any? { |period| period.closed_on.nil? }

    matched = periods.select { |period| period.closed_on >= issued_on }
    return Result.new(status: :missing_period, accounting_deadline: nil) if matched.empty?
    return Result.new(status: :ambiguous_period, accounting_deadline: nil) unless matched.one?

    Result.new(status: :known, accounting_deadline: matched.first.closed_on.advance(years: 10))
  end
end
