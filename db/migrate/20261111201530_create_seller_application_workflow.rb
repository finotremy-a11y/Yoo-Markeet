class CreateSellerApplicationWorkflow < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :seller, :boolean, default: false, null: false
    add_index :users, :seller

    create_table :seller_application_classifications do |t|
      t.string :classification_type, null: false
      t.string :name, null: false
      t.boolean :active, default: true, null: false
      t.timestamps
      t.index [ :classification_type, :name ], unique: true, name: "index_seller_application_classifications_on_type_and_name"
      t.index [ :classification_type, :active ]
    end

    create_table :seller_document_requirements do |t|
      t.references :legal_form, foreign_key: { to_table: :seller_application_classifications }
      t.references :activity, foreign_key: { to_table: :seller_application_classifications }
      t.string :name, null: false
      t.text :description, null: false
      t.boolean :required, default: true, null: false
      t.boolean :active, default: true, null: false
      t.timestamps
      t.index [ :legal_form_id, :activity_id, :active ], name: "index_seller_document_requirements_on_scope_and_status"
    end

    create_table :seller_applications do |t|
      t.references :user, null: false, foreign_key: true, index: { unique: true }
      t.string :status, null: false, default: "draft"
      t.timestamps
      t.check_constraint "status IN ('draft', 'under_review', 'changes_requested', 'accepted', 'rejected')", name: "seller_applications_status_check"
    end

    create_table :seller_application_versions do |t|
      t.references :seller_application, null: false, foreign_key: true
      t.integer :version_number, null: false
      t.references :legal_form, foreign_key: { to_table: :seller_application_classifications }
      t.references :activity, foreign_key: { to_table: :seller_application_classifications }
      t.string :contact_name
      t.string :contact_email
      t.string :contact_phone
      t.string :business_name
      t.string :siret
      t.string :vat_number
      t.text :activity_description
      t.string :address_line_1
      t.string :address_line_2
      t.string :postal_code
      t.string :city
      t.text :products_description
      t.datetime :submitted_at
      t.jsonb :document_requirements_snapshot, default: [], null: false
      t.timestamps
      t.index [ :seller_application_id, :version_number ], unique: true, name: "index_seller_application_versions_on_application_and_number"
    end

    create_table :seller_application_documents do |t|
      t.references :seller_application_version, null: false, foreign_key: true, index: { name: "index_seller_documents_on_version" }
      t.references :seller_document_requirement, foreign_key: true
      t.string :requirement_name, null: false
      t.string :scan_status, null: false, default: "pending"
      t.string :scan_result
      t.datetime :scanned_at
      t.timestamps
      t.check_constraint "scan_status IN ('pending', 'clean', 'rejected')", name: "seller_application_documents_scan_status_check"
    end

    create_table :seller_application_events do |t|
      t.references :seller_application, null: false, foreign_key: true
      t.references :seller_application_version, foreign_key: true
      t.references :actor, foreign_key: { to_table: :users }
      t.string :event_type, null: false
      t.string :from_status
      t.string :to_status
      t.text :reason
      t.datetime :occurred_at, null: false
      t.timestamps
      t.index [ :seller_application_id, :occurred_at ], name: "index_seller_application_events_on_application_and_time"
    end
  end
end
