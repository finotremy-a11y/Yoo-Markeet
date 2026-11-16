class CreateShops < ActiveRecord::Migration[8.1]
  def change
    create_table :shops do |t|
      t.references :user, null: false, foreign_key: true, index: { unique: true }
      t.references :seller_application, null: false, foreign_key: true, index: { unique: true }
      t.string :name, null: false
      t.text :description
      t.string :contact_email
      t.string :contact_phone
      t.string :address_line_1
      t.string :address_line_2
      t.string :postal_code
      t.string :city
      t.timestamps
    end
  end
end
