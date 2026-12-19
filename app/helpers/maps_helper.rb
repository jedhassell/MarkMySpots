module MapsHelper
  JSON_LD_MARKER_LIMIT = 200

  def map_json_ld(map, markers, description:)
    {
      "@context" => "https://schema.org",
      "@type" => "ItemList",
      "name" => map.title,
      "description" => description,
      "url" => map_url(map.slug),
      "numberOfItems" => markers.size,
      "itemListElement" => markers.first(JSON_LD_MARKER_LIMIT).each_with_index.map do |marker, idx|
        place = {
          "@type" => "Place",
          "name" => marker.title,
          "url" => map_url(map.slug, spot: marker.id),
          "geo" => {
            "@type" => "GeoCoordinates",
            "latitude" => marker.latitude.to_f,
            "longitude" => marker.longitude.to_f
          }
        }
        place["address"] = marker.address if marker.address.present?
        excerpt = marker.plain_excerpt(limit: 260)
        place["description"] = excerpt if excerpt.present?

        {
          "@type" => "ListItem",
          "position" => idx + 1,
          "item" => place
        }
      end
    }
  end
end
