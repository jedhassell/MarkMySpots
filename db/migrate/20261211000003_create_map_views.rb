class CreateMapViews < ActiveRecord::Migration[8.1]
  def change
    create_table :map_views do |t|
      t.references :map, null: false, foreign_key: true
      t.string :ip_address

      t.timestamps
    end

    add_index :map_views, [ :map_id, :created_at ]
  end
end
