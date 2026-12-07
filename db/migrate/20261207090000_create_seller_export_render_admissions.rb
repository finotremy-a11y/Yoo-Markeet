class CreateSellerExportRenderAdmissions < ActiveRecord::Migration[8.1]
  def up
    create_table :seller_export_render_slots, id: :integer do |t|
      t.check_constraint "id IN (1, 2)", name: "seller_export_render_slots_fixed_ids"
    end
    execute "INSERT INTO seller_export_render_slots (id) VALUES (1), (2)"

    create_table :seller_export_render_admissions do |t|
      t.references :shop, null: false, foreign_key: true, index: { unique: true }
      t.references :user, null: false, foreign_key: true
      t.references :session, foreign_key: { on_delete: :nullify }
      t.bigint :captured_session_id, null: false
      t.references :seller_export_render_slot, type: :integer, null: false,
        foreign_key: true, index: { unique: true }
      t.bigint :shop_context_version, null: false
      t.bigint :membership_id
      t.bigint :domain_permission_id
      t.bigint :exports_permission_id
      t.string :domain, null: false
      t.string :format, null: false
      t.date :from_date
      t.date :to_date
      t.uuid :fencing_token, null: false, index: { unique: true }
      t.timestamps
      t.check_constraint "shop_context_version > 0", name: "seller_export_render_admissions_context"
      t.check_constraint "captured_session_id > 0", name: "seller_export_render_admissions_session"
      t.check_constraint "format IN ('csv', 'pdf')", name: "seller_export_render_admissions_format"
      t.check_constraint <<~SQL.squish, name: "seller_export_render_admissions_domain"
        (domain = 'orders' AND from_date IS NOT NULL AND to_date IS NOT NULL
          AND to_date >= from_date AND to_date - from_date < 90)
        OR (domain = 'professional_customers' AND from_date IS NULL AND to_date IS NULL)
      SQL
      t.check_constraint <<~SQL.squish, name: "seller_export_render_admissions_permissions"
        (membership_id IS NULL AND domain_permission_id IS NULL AND exports_permission_id IS NULL)
        OR (membership_id IS NOT NULL AND domain_permission_id IS NOT NULL AND exports_permission_id IS NOT NULL)
      SQL
    end
  end

  def down
    drop_table :seller_export_render_admissions
    drop_table :seller_export_render_slots
  end
end
