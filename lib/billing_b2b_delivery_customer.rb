module BillingB2bDeliveryCustomer
  class Invalid < StandardError; end

  def self.name!(note_snapshot:, order_summary:, note_customer_id:, order_customer_id:)
    unless note_customer_id.is_a?(Integer) && note_customer_id.positive? &&
        order_customer_id == note_customer_id && note_snapshot.is_a?(Hash) && order_summary.is_a?(Hash)
      raise Invalid, "Invalid professional identity"
    end

    note_professional = note_snapshot["professional"]
    order_professional = order_summary["professional"]
    unless note_professional.is_a?(Hash) && order_professional.is_a?(Hash) &&
        note_professional["customer_id"].is_a?(Integer) && order_professional["customer_id"].is_a?(Integer) &&
        note_professional["customer_id"] == note_customer_id && order_professional["customer_id"] == note_customer_id
      raise Invalid, "Professional identity does not match"
    end

    name = note_professional["name"]
    unless name.is_a?(String) && name.valid_encoding? && (name.encoding == Encoding::UTF_8 || name.ascii_only?) &&
        name.length.between?(1, 200) &&
        !name.match?(/\A[[:space:]]*\z/u) && !name.match?(/[\p{Cc}\p{Cf}]/u) &&
        order_professional["name"] == name
      raise Invalid, "Professional name does not match"
    end

    name
  end

  def self.present_in_pdf_text?(text:, name:)
    return false unless [ text, name ].all? do |value|
      value.is_a?(String) && value.valid_encoding? && (value.encoding == Encoding::UTF_8 || value.ascii_only?)
    end

    words = name.split(/[[:space:]]+/u).reject(&:empty?)
    return false if words.empty?

    pattern = words.map { |word| word.each_char.map { |character| Regexp.escape(character) }.join("[[:space:]]*") }
      .join("[[:space:]]+")
    text.match?(Regexp.new("(?:\\A|\\n)[[:space:]]*CUSTOMER[[:space:]]+#{pattern}[[:space:]]+DELIVERY(?:[[:space:]]|\\z)"))
  end
end
