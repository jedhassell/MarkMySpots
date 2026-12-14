class CreateMarkers < ActiveRecord::Migration[8.1]
  def change
    create_table :markers do |t|
      t.references :map, null: false, foreign_key: true
      t.string :title, null: false
      t.string :address
      t.decimal :latitude, precision: 10, scale: 6, null: false
      t.decimal :longitude, precision: 10, scale: 6, null: false
      t.string :color, null: false, default: "coral"
      t.string :icon, null: false, default: "pin"

      t.timestamps
    end

    add_index :markers, [ :map_id, :created_at ]
  end
end
