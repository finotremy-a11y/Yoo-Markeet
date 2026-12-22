require_relative "../../lib/billing_isolated_schema_guard"

class AddB2bProofRetentionContestIndex < ActiveRecord::Migration[8.1]
  def change
    raise BillingIsolatedSchemaGuard::Unavailable unless ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] == "1" &&
      ENV["BILLING_B2B_SYNTHETIC_RETENTION_TEST"] == "1"
    BillingIsolatedSchemaGuard.verify!

    add_index :billing_b2b_delivery_proof_events, [ :shop_id, :proof_id ],
      where: "action = 'contest'", name: "index_b2b_proof_retention_contests"
  end
end
