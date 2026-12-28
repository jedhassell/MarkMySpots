module MapsHelper
  JSON_LD_MARKER_LIMIT = 200

  MARKER_ICON_PATHS = {
    "pin" => '<circle cx="12" cy="12" r="4" fill="currentColor"/>',
    "utensils" => '<path d="M5 4v6c0 1 .8 1.8 1.8 1.8h2.4c1 0 1.8-.8 1.8-1.8V4M8 4v16M18 14V4a4 4 0 0 0-4 4v4c0 1 .8 1.8 1.8 1.8H18v6.2" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
    "coffee" => '<path d="M16 9h1a3 3 0 1 1 0 6h-1M4 9h12v7a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V9Z" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
    "camera" => '<path d="M14.5 6h-5L7.5 8H5a2 2 0 0 0-2 2v7a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7a2 2 0 0 0-2-2h-2.5L14.5 6z" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/><circle cx="12" cy="13" r="2.7" fill="none" stroke="currentColor" stroke-width="2"/>',
    "bed" => '<path d="M3 6v12M3 10h16a2 2 0 0 1 2 2v6M3 15h18M7 10v5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
    "tree" => '<path d="M12 20v-5M17 15H7l5-10 5 10z" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
    "star" => '<polygon points="12 4 14.6 9.3 20.4 10.1 16.2 14.2 17.2 20 12 17.2 6.8 20 7.8 14.2 3.6 10.1 9.4 9.3 12 4" fill="currentColor"/>',
    "bag" => '<path d="M6 4 4 8v11a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8l-2-4H6ZM4 8h16M15 11a3 3 0 0 1-6 0" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>'
  }.freeze

  def marker_icon_svg(icon_key, css_class: "w-4 h-4")
    inner = MARKER_ICON_PATHS.fetch(icon_key.to_s, MARKER_ICON_PATHS["pin"])
    tag.svg(inner.html_safe, viewBox: "0 0 24 24", class: css_class, aria: { hidden: true })
  end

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
