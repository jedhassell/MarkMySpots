# frozen_string_literal: true

require "net/http"
require "json"

module PlaceGeocoder
  extend self

  USER_AGENT = "MarkMySpots/2.0 (Rails Collaborative Maps)"
  PHOTON_HOST = "photon.komoot.io"
  NOMINATIM_HOST = "nominatim.openstreetmap.org"
  US_CENSUS_HOST = "geocoding.geo.census.gov"
  PHOTON_COOLDOWN_KEY = "place_geocoder:photon_unavailable"
  PHOTON_COOLDOWN_DURATION = 3.minutes
  NOMINATIM_COOLDOWN_KEY = "place_geocoder:nominatim_unavailable"
  NOMINATIM_COOLDOWN_DURATION = 30.seconds
  SEARCH_CACHE_TTL = 1.hour
  REVERSE_CACHE_TTL = 6.hours
  MAX_PHOTON_BIAS_ZOOM = 13
  UNIT_NUMBER_PATTERN = /,?\s+(?:(?:#\s*)|(?:(?:suite|ste|apt|apartment|unit|bldg|building|fl|floor|rm|room)\.?\s+#?))(?:[a-z0-9-]*\d[a-z0-9-]*|[a-z])(?=\s*(?:,|\z))/i

  def strip_unit_number(text)
    text.to_s.gsub(UNIT_NUMBER_PATTERN, "").gsub(/\s*,\s*,+/, ",").gsub(/\s{2,}/, " ").strip
  end

  def street_address_query?(text)
    text.to_s.match?(/\b\d+\s+[A-Za-z]/)
  end

  def search_places(query, viewport: nil, limit: 6)
    raw = query.to_s.strip
    cleaned = strip_unit_number(raw)
    cleaned = raw if cleaned.length < 2
    return [] if cleaned.length < 2

    cache_key = search_cache_key(cleaned, viewport, limit)
    cached = geocode_cache.read(cache_key)
    return cached if cached.is_a?(Array) && cached.any?

    results = search_photon_scoped(cleaned, viewport)
    results = search_nominatim(cleaned, viewport) if results.empty? && !nominatim_unavailable?
    results = search_us_census(cleaned, viewport) if results.empty? && street_address_query?(cleaned)
    final = results.first(limit)

    geocode_cache.write(cache_key, final, expires_in: SEARCH_CACHE_TTL) if final.any?
    final
  end

  def reverse_geocode(lat, lng)
    lat_f = lat.to_f
    lng_f = lng.to_f
    return "" if lat_f.zero? && lng_f.zero?

    cache_key = "place_geocoder:reverse:#{lat_f.round(4)}:#{lng_f.round(4)}"
    cached = geocode_cache.read(cache_key)
    return cached if cached.is_a?(String) && cached.present?
    return "" if nominatim_unavailable?

    address = reverse_nominatim(lat_f, lng_f).to_s
    geocode_cache.write(cache_key, address, expires_in: REVERSE_CACHE_TTL) if address.present?
    address
  end

  private

  def geocode_cache
    Rails.cache
  end

  def search_cache_key(query, viewport, limit)
    vp_part =
      if viewport
        bbox = viewport[:bbox]
        bbox_part = bbox ? [ bbox[:west], bbox[:south], bbox[:east], bbox[:north] ].map { |v| v.to_f.round(2) }.join(",") : ""
        "#{viewport[:lat].to_f.round(2)}:#{viewport[:lng].to_f.round(2)}:#{viewport[:zoom].to_i}:#{bbox_part}"
      else
        "global"
      end
    "place_geocoder:search:#{query.downcase}:#{vp_part}:#{limit}"
  end

  def photon_unavailable?
    geocode_cache.exist?(PHOTON_COOLDOWN_KEY)
  end

  def mark_photon_unavailable!
    geocode_cache.write(PHOTON_COOLDOWN_KEY, true, expires_in: PHOTON_COOLDOWN_DURATION)
  end

  def nominatim_unavailable?
    geocode_cache.exist?(NOMINATIM_COOLDOWN_KEY)
  end

  def mark_nominatim_unavailable!
    geocode_cache.write(NOMINATIM_COOLDOWN_KEY, true, expires_in: NOMINATIM_COOLDOWN_DURATION)
  end

  def search_photon_scoped(query, viewport)
    return [] if photon_unavailable?

    if viewport
      biased = search_photon(query, viewport: viewport, limit: 12)
      if biased.any?
        in_view, outside = partition_by_viewport(biased, viewport[:bbox])
        return deduplicate_results(in_view + outside)
      end

      return [] if photon_unavailable?
    end

    deduplicate_results(search_photon(query, viewport: nil, limit: 8))
  end

  def search_photon(query, viewport:, limit: 8)
    uri = URI("https://#{PHOTON_HOST}/api/")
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

  def search_us_census(query, viewport)
    uri = URI("https://#{US_CENSUS_HOST}/geocoder/locations/onelineaddress")
    uri.query = URI.encode_www_form(address: query, benchmark: "Public_AR_Current", format: "json")

    data = fetch_json(uri)
    matches = data.is_a?(Hash) ? data.dig("result", "addressMatches") : nil
    return [] unless matches.is_a?(Array)

    items = matches.filter_map do |match|
      coords = match["coordinates"]
      next unless coords.is_a?(Hash) && coords["y"] && coords["x"]

      lat = coords["y"].to_f.round(6)
      lng = coords["x"].to_f.round(6)
      matched_addr = match["matchedAddress"].to_s.strip
      parts = matched_addr.split(", ")
      {
        name: parts.first.presence || query,
        address: parts.drop(1).join(", ").presence || matched_addr,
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
    is_photon = uri.host == PHOTON_HOST
    is_nominatim = uri.host == NOMINATIM_HOST
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = is_photon ? 2 : 3
    http.read_timeout = is_photon ? 3 : 4

    req = Net::HTTP::Get.new(uri)
    req["User-Agent"] = USER_AGENT
    req["Accept"] = "application/json"

    res = http.request(req)
    unless res.is_a?(Net::HTTPSuccess)
      status = res.code.to_i
      Rails.logger.warn("Geocode HTTP #{status} (#{uri.host})")
      mark_photon_unavailable! if is_photon && (status == 429 || status >= 500)
      mark_nominatim_unavailable! if is_nominatim && (status == 429 || status == 403 || status >= 500)
      return nil
    end

    JSON.parse(res.body)
  rescue StandardError => e
    mark_photon_unavailable! if uri.host == PHOTON_HOST
    mark_nominatim_unavailable! if uri.host == NOMINATIM_HOST
    Rails.logger.warn("Geocode request failed (#{uri.host}): #{e.message}")
    nil
  end
end
