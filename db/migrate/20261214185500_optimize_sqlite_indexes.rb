class OptimizeSqliteIndexes < ActiveRecord::Migration[8.1]
  def change
    # Maps: fast /metrics sorting by views and time-window queries (24h/7d/14d/30d)
    add_index :maps, :created_at
    add_index :maps, [ :views_count, :created_at ]

    # Markers: fast /metrics time-window counts & recent markers list (no temp B-tree sort)
    add_index :markers, :created_at

    # Map views: covering range search for /metrics 24h/7d/14d/30d counts & per-map 7d views
    add_index :map_views, [ :created_at, :map_id ]

    # Remove redundant single-column indexes already covered by leftmost prefix of [:map_id, :created_at]
    remove_index :map_views, :map_id
    remove_index :markers, :map_id
  end
end
