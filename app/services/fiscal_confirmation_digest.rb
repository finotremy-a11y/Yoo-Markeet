class FiscalConfirmationDigest
  PREFIX = "v1:".freeze

  def self.call(confirmation:, proposal_id:, order_id:)
    raise ArgumentError, "Fiscal confirmation must be an object" unless confirmation.is_a?(Hash)
    unless [ proposal_id, order_id ].all? { |id| id.is_a?(Integer) && id.positive? }
      raise ArgumentError, "Persisted proposal and order are required"
    end

    envelope = { "version" => 1, "order_id" => order_id, "proposal_id" => proposal_id, "confirmation" => confirmation }
    PREFIX + Digest::SHA256.hexdigest(JSON.generate(canonical(envelope)))
  end

  def self.canonical(value)
    case value
    when Hash
      raise ArgumentError, "Fiscal confirmation keys must be strings" unless value.keys.all? { |key| key.is_a?(String) }

      value.keys.sort.to_h { |key| [ key, canonical(value.fetch(key)) ] }
    when Array
      value.map { |item| canonical(item) }
    when String, Integer, TrueClass, FalseClass, NilClass
      value
    else
      raise ArgumentError, "Unsupported fiscal confirmation value"
    end
  end
  private_class_method :canonical
end
