class IndexSellerExportPublishedClaims < ActiveRecord::Migration[8.1]
  def change
    add_index :seller_export_render_claims, %i[shop_id published_export_id],
      name: "idx_seller_export_claims_on_shop_and_publication",
      where: "published_export_id IS NOT NULL"
  end
end
