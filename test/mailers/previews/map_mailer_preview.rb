class MapMailerPreview < ActionMailer::Preview
  def open_map
    map = Map.find_by(slug: "example") || Map.new(title: "North Bay Breweries", slug: "north-bay-breweries")
    MapMailer.map_created(map, "you@example.com")
  end

  def protected_map
    map = Map.new(title: "North Bay Breweries", slug: "north-bay-breweries", edit_secret: "coastal-hops-2026")
    MapMailer.map_created(map, "you@example.com")
  end
end
