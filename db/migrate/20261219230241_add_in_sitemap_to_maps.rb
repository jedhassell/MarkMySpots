class AddInSitemapToMaps < ActiveRecord::Migration[8.1]
  def change
    add_column :maps, :in_sitemap, :boolean, default: false, null: false
    add_index :maps, :in_sitemap
  end
end
