class InvoiceDraftSelectionSummary
  Result = Data.define(:basis, :amount_cents, :errors)

  def self.call(notes:, reasons:)
    return Result.new(basis: nil, amount_cents: nil, errors: []) if notes.empty?

    bases = []
    unknown_basis = false
    invalid_sources = false
    notes.each do |note|
      snapshot = note.snapshot
      items = snapshot.is_a?(Hash) ? snapshot["items"] : nil
      if !items.is_a?(Array) || items.empty?
        unknown_basis = true
      else
        items.each do |item|
          basis = item.is_a?(Hash) ? item["price_basis"] : nil
          %w[ht ttc].include?(basis) ? bases << basis : unknown_basis = true
        end
      end
      invalid_sources ||= reasons.fetch(note.id).any? || !snapshot.is_a?(Hash) ||
        !InvoiceDraftSourceCheck.cents?(snapshot["total_cents"])
    end
    errors = []
    errors << :unknown_basis if unknown_basis
    errors << :mixed_price_bases if bases.uniq.size > 1
    errors << :invalid_sources if invalid_sources
    return Result.new(basis: nil, amount_cents: nil, errors:) if errors.any?

    Result.new(basis: bases.first, amount_cents: notes.sum { |note| note.snapshot.fetch("total_cents") }, errors: [])
  end
end
