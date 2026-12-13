class MapView < ApplicationRecord
  belongs_to :map, counter_cache: :views_count
end
