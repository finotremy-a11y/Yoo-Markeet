require "bigdecimal"
require Rails.root.join("lib/billing_isolated_schema_guard")

# Arithmetic snapshot only: callers remain responsible for access and issuance eligibility.
# Restricted to the verified isolated test database, BillingFeature enabled, and
# BILLING_B2C_FISCAL_CALCULATION_TEST=1, checked before inspecting the order.
# invoice!(order:) reads Order/OrderItem snapshots, never summary or live product prices.
# Every ordered quantity is included; callers must separately verify the actual handover.
# No persistence, authorization, legal consumer-status determination, or document issuance.
#
# Result: string-keyed hash; cents are Integers, quantities/rates exact decimal Strings.
# {
#   "source_order_id" => Integer, "shop_id" => Integer, "currency" => "EUR",
#   "commercial_totals" => { "subtotal_cents", "fee_cents", "total_cents" => Integer },
#   "lines" => [{
#     "source_item_id" => Integer, "quantity" => String,
#     "base_cents" => Integer, "commercial_cents" => Integer,
#     "tax_rate_percent" => String, "tax_treatment" => String, "tax_legal_reference" => String | nil,
#     "item" => { whitelisted OrderItem attributes, "price_rule" => { "fiscal" => copied snapshot } }
#   }],
#   "fees" => [{
#     "allocation_key" => String, "base_cents" => Integer, "commercial_cents" => Integer,
#     "tax_rate_percent" => String, "tax_treatment" => String, "tax_legal_reference" => String | nil,
#     "item" => { "price_basis" => "ht" | "ttc" }, "calculation_version" => 1,
#     "allocation_method" => String,
#     "allocation_bases" => [{ "tax_rate_percent" => String, "net_ht_cents", "gross_ht_cents" => Integer }],
#     "qualification_origin" => "derived", "evidence_reference" => nil
#   }],
#   "totals" => {
#     "base_cents", "tax_cents", "total_cents" => Integer,
#     "rates" => [{ "tax_rate_percent" => String, "base_cents", "tax_cents", "total_cents" => Integer }],
#     "qualifications" => [{
#       "tax_rate_percent" => String, "tax_treatment" => String,
#       "tax_legal_reference" => String | nil, "base_cents" => Integer
#     }]
#   }
# }
# Tax is rounded per rate on products plus fees, never assigned per individual line.
# HT commercial totals reconcile to fiscal bases; TTC totals reconcile to fiscal TTC.
# Positive fees need a matching explicit basis. Multirate TTC fees and fee qualifications
# requiring evidence (including zero rate) are refused, not inferred or silently corrected.
# Invalid exposes #code; returned structures are detached but not persisted/frozen.
class BillingB2cFiscalCalculation
  class Unavailable < StandardError; end

  FLAG = "BILLING_B2C_FISCAL_CALCULATION_TEST"

  class Invalid < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super(code.to_s)
    end
  end

  ITEM_FIELDS = %w[id product_id product_name quantity unit_code unit_price_cents line_total_cents
                  price_basis tax_rate_percent tax_treatment tax_legal_reference].freeze
  private_constant :ITEM_FIELDS

  def self.invoice!(order:)
    require_test_access!

    unless order.is_a?(Order) && positive_id?(order.id) && positive_id?(order.shop_id)
      raise Invalid.new(:invalid_order)
    end
    raise Invalid.new(:professional_order) unless order.professional_customer_id.nil?
    raise Invalid.new(:order_unavailable) unless %w[ready in_delivery delivered].include?(order.status)

    items = order.order_items.to_a
    raise Invalid.new(:missing_items) if items.empty?
    unless items.all? { |item| item.is_a?(OrderItem) && positive_id?(item.id) &&
        item.order_id == order.id && item.shop_id == order.shop_id } &&
        items.map(&:id).uniq.size == items.size
      raise Invalid.new(:invalid_item_identity)
    end
    unless [ order.subtotal_cents, order.fee_cents, order.total_cents ].all? { |cents| cents.is_a?(Integer) && cents >= 0 } &&
        order.subtotal_cents == items.sum(&:line_total_cents) &&
        order.total_cents == order.subtotal_cents + order.fee_cents
      raise Invalid.new(:commercial_mismatch)
    end
    unless order.fee_price_basis.nil? || %w[ht ttc].include?(order.fee_price_basis)
      raise Invalid.new(:missing_fee_basis)
    end

    snapshots = items.sort_by(&:id).map do |item|
      unless UnitOfMeasure.codes.include?(item.unit_code) && FiscalRate.valid?(item.tax_rate_percent) &&
          item.price_rule.is_a?(Hash)
        raise Invalid.new(:invalid_fiscal_line)
      end
      item.attributes.slice(*ITEM_FIELDS).deep_dup.merge(
        "quantity" => ExactQuantity.parse(item.quantity).to_s("F"),
        "tax_rate_percent" => item.tax_rate_percent.to_s("F"),
        "price_rule" => { "fiscal" => item.price_rule["fiscal"].deep_dup }
      )
    end
    calculation = BillingFiscalCalculation.items!(items: snapshots,
      fee_cents: order.fee_cents, fee_basis: order.fee_price_basis&.dup)
    BillingFiscalCalculation.reconcile_items!(source_id: order.id, calculation:)
    calculation.merge("source_order_id" => order.id, "shop_id" => order.shop_id, "currency" => "EUR",
      "commercial_totals" => { "subtotal_cents" => order.subtotal_cents, "fee_cents" => order.fee_cents,
                              "total_cents" => order.total_cents })
  rescue BillingFiscalCalculation::Invalid, FiscalDocumentTotals::Invalid, FiscalFeeAllocation::Invalid,
      FiscalTaxTotals::Invalid, FiscalPreparationReconciliation::Invalid => error
    raise Invalid.new(error.code), cause: error
  rescue FiscalTtcConversion::Unreconstructible => error
    raise Invalid.new(:unreconstructible_ttc), cause: error
  rescue FiscalPreparationReconciliation::Mismatch => error
    raise Invalid.new(:fiscal_reconciliation_mismatch), cause: error
  rescue KeyError, ArgumentError, TypeError => error
    raise Invalid.new(:incomplete_or_invalid_fiscal_source), cause: error
  end

  def self.require_test_access!
    unless BillingFeature.enabled? && ENV[FLAG] == "1"
      raise Unavailable, "B2C fiscal test calculation requires explicit opt-in"
    end

    BillingIsolatedSchemaGuard.verify!
  rescue BillingIsolatedSchemaGuard::Unavailable => error
    raise Unavailable, error.message
  end
  private_class_method :require_test_access!

  def self.positive_id?(id)
    id.is_a?(Integer) && id.positive?
  end
  private_class_method :positive_id?
end
