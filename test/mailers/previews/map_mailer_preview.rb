class MapMailerPreview < ActionMailer::Preview
  def open_map
    map = Map.find_by(slug: "example") || Map.find_or_create_by!(slug: "preview-open-map") { |m| m.title = "North Bay Breweries" }
    MapMailer.map_created(map, "you@example.com")
  end

  def protected_map
    map = Map.first || Map.find_or_create_by!(slug: "preview-locked-map") do |m|
      m.title = "North Bay Breweries"
      m.edit_secret = "coastal-hops-2026"
    end
    MapMailer.map_created(map, "you@example.com")
  end
end
