class CreateMaps < ActiveRecord::Migration[8.1]
  def change
    create_table :maps do |t|
      t.string :slug, null: false
      t.string :title, null: false
      t.text :description
      t.string :edit_secret_digest
      t.string :basemap, null: false, default: "voyager"
      t.integer :views_count, null: false, default: 0

      t.timestamps
    end

    add_index :maps, :slug, unique: true
  end
end
