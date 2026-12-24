# frozen_string_literal: true

require "net/http"
require "json"

module PlaceGeocoder
  extend self

  USER_AGENT = "MarkMySpots/2.0 (Rails Collaborative Maps)"
  MAX_PHOTON_BIAS_ZOOM = 13

  def search_places(query, viewport: nil, limit: 6)
    cleaned = query.to_s.strip
    return [] if cleaned.length < 2

    results = search_photon_scoped(cleaned, viewport)
    results = search_nominatim(cleaned, viewport) if results.empty?

    results.first(limit)
  end

  def reverse_geocode(lat, lng)
    lat_f = lat.to_f
    lng_f = lng.to_f
    return "" if lat_f.zero? && lng_f.zero?

    reverse_nominatim(lat_f, lng_f).to_s
  end

  private

  def search_photon_scoped(query, viewport)
    if viewport
      biased = search_photon(query, viewport: viewport, limit: 12)
      if biased.any?
        in_view, outside = partition_by_viewport(biased, viewport[:bbox])
        return deduplicate_results(in_view + outside)
      end
    end

    deduplicate_results(search_photon(query, viewport: nil, limit: 8))
  end

  def search_photon(query, viewport:, limit: 8)
    uri = URI("https://photon.komoot.io/api/")
    query_params = { q: query, limit: limit, lang: "en" }
    if viewport
      query_params[:lat] = viewport[:lat].round(5)
      query_params[:lon] = viewport[:lng].round(5)
      query_params[:zoom] = viewport[:zoom].clamp(1, MAX_PHOTON_BIAS_ZOOM) if viewport[:zoom]
      query_params[:location_bias_scale] = 0.5
    end
    uri.query = URI.encode_www_form(query_params)

    data = fetch_json(uri)
    return [] unless data.is_a?(Hash) && data["features"].is_a?(Array)

    data["features"].filter_map do |feature|
      coords = feature.dig("geometry", "coordinates")
      props = feature["properties"] || {}
      next unless coords.is_a?(Array) && coords.length >= 2

      name = props["name"].presence || [ props["housenumber"], props["street"] ].compact.join(" ").presence || props["city"]
      address_parts = [
        [ props["housenumber"], props["street"] ].compact.join(" ").presence,
        props["city"],
        props["state"],
        props["country"]
      ].compact.uniq
      address_parts.delete(name) if address_parts.first == name

      lat = coords[1].to_f.round(6)
      lng = coords[0].to_f.round(6)

      {
        name: name.presence || query,
        address: address_parts.join(", "),
        latitude: lat,
        longitude: lng,
        in_view: point_in_bbox?(lat, lng, viewport&.dig(:bbox))
      }
    end
  end

  def search_nominatim(query, viewport)
    uri = URI("https://nominatim.openstreetmap.org/search")
    query_params = { q: query, format: "jsonv2", limit: 8, addressdetails: 1 }
    if viewport && viewport[:bbox]
      b = viewport[:bbox]
      query_params[:viewbox] = "#{b[:west]},#{b[:north]},#{b[:east]},#{b[:south]}"
    end
    uri.query = URI.encode_www_form(query_params)

    data = fetch_json(uri)
    return [] unless data.is_a?(Array)

    items = data.map do |item|
      display = item["display_name"].to_s
      parts = display.split(", ")
      lat = item["lat"].to_f.round(6)
      lng = item["lon"].to_f.round(6)
      {
        name: item["name"].presence || parts.first || query,
        address: parts.drop(1).first(3).join(", "),
        latitude: lat,
        longitude: lng,
        in_view: point_in_bbox?(lat, lng, viewport&.dig(:bbox))
      }
    end

    in_view, outside = items.partition { |i| i[:in_view] }
    if viewport
      outside = outside.sort_by { |i| haversine_km(viewport[:lat], viewport[:lng], i[:latitude], i[:longitude]) }
    end
    deduplicate_results(in_view + outside)
  end

  def haversine_km(lat1, lng1, lat2, lng2)
    rad = Math::PI / 180.0
    dlat = (lat2 - lat1) * rad
    dlng = (lng2 - lng1) * rad
    a = Math.sin(dlat / 2)**2 + Math.cos(lat1 * rad) * Math.cos(lat2 * rad) * Math.sin(dlng / 2)**2
    6371.0 * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a))
  end

  def partition_by_viewport(results, bbox)
    return [ [], results ] unless bbox

    results.partition { |item| item[:in_view] }
  end

  def point_in_bbox?(lat, lng, bbox)
    return false unless bbox

    lng >= bbox[:west] && lng <= bbox[:east] && lat >= bbox[:south] && lat <= bbox[:north]
  end

  def deduplicate_results(results)
    seen = {}
    results.each_with_object([]) do |item, acc|
      key = "#{item[:name].to_s.downcase}|#{item[:address].to_s.downcase}"
      next if seen[key]

      seen[key] = true
      acc << item
    end
  end

  def reverse_nominatim(lat, lng)
    uri = URI("https://nominatim.openstreetmap.org/reverse")
    uri.query = URI.encode_www_form(lat: lat, lon: lng, format: "jsonv2")
    data = fetch_json(uri)
    return "" unless data.is_a?(Hash)

    addr = data["address"] || {}
    street = [ addr["house_number"], addr["road"] ].compact.join(" ").presence
    city = addr["city"] || addr["town"] || addr["village"] || addr["hamlet"]
    parts = [ street, city, addr["state"], addr["country"] ].compact.uniq
    parts.any? ? parts.join(", ") : data["display_name"].to_s.split(", ").first(3).join(", ")
  end

  def fetch_json(uri)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = 3
    http.read_timeout = 4

    req = Net::HTTP::Get.new(uri)
    req["User-Agent"] = USER_AGENT
    req["Accept"] = "application/json"

    res = http.request(req)
    return nil unless res.is_a?(Net::HTTPSuccess)

    JSON.parse(res.body)
  rescue StandardError => e
    Rails.logger.warn("Geocode request failed (#{uri.host}): #{e.message}")
    nil
  end
end
