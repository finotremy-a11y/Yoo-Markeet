class BillingB2cFacts
  VALUES = {
    consumer_status: %i[consumer professional],
    sale_country: %i[france other],
    sales_channel: %i[in_person distance],
    invoice_request: %i[requested not_requested],
    payment_method: %i[cash card bank_transfer other],
    durable_contract_confirmation: %i[provided not_provided]
  }.transform_values(&:freeze).freeze
  SOURCES = %i[order_snapshot customer_statement seller_statement manual_review].freeze

  Observation = Data.define(:shop_id, :order_id, :field, :value, :source, :verified)
  Claim = Data.define(:value, :source, :verified)
  Fact = Data.define(:state, :value, :claims)
  Result = Data.define(:shop_id, :order_id, :facts)

  def self.call(order_id:, actor:, observations:)
    BillingB2cTestAccess.with_order!(order_id: order_id, actor: actor, flag: "BILLING_B2C_FACTS_TEST") do |order|
      raise ArgumentError, "Invalid B2C observations" unless observations.is_a?(Array)

      observations.each do |observation|
        unless observation.is_a?(Observation) && observation.shop_id == order.shop_id &&
            observation.order_id == order.id && VALUES.key?(observation.field) &&
            VALUES.fetch(observation.field).include?(observation.value) && SOURCES.include?(observation.source) &&
            [ true, false ].include?(observation.verified)
          raise ArgumentError, "Invalid B2C observation"
        end
      end

      facts = VALUES.to_h do |field, _values|
        claims = observations.select { |observation| observation.field == field }
          .map { |observation| Claim.new(value: observation.value, source: observation.source,
            verified: observation.verified) }.uniq.freeze
        values = claims.map(&:value).uniq
        state = if values.size > 1
          :contradictory
        elsif claims.any?(&:verified)
          :confirmed
        else
          :unknown
        end
        [ field, Fact.new(state: state, value: state == :confirmed ? values.first : nil, claims: claims) ]
      end.freeze
      Result.new(shop_id: order.shop_id, order_id: order.id, facts: facts)
    end
  end
end
