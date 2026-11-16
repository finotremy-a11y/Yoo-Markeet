class CreateMunicipalities < ActiveRecord::Migration[8.1]
  def change
    create_table :municipalities do |t|
      t.string :code, null: false
      t.string :name, null: false
      t.jsonb :postal_codes, null: false, default: []
      t.decimal :latitude, precision: 10, scale: 6, null: false
      t.decimal :longitude, precision: 10, scale: 6, null: false
      t.timestamps
    end
    add_index :municipalities, :code, unique: true
    add_index :municipalities, "lower(name)", name: "index_municipalities_on_lower_name"
    add_reference :shops, :municipality, foreign_key: true
    add_check_constraint :municipalities, "latitude BETWEEN -90 AND 90 AND longitude BETWEEN -180 AND 180", name: "municipalities_coordinates_check"
  end
end
