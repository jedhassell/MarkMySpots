class GeocodesController < ApplicationController
  include PlaceGeocoder

  def search
    query = params[:q].to_s.strip
    return render json: [] if query.length < 2

    expires_in 5.minutes, public: true
    render json: search_places(query, viewport: parse_viewport, limit: 6)
  end

  def reverse
    lat = params[:lat].to_f
    lng = params[:lng].to_f
    return render json: { address: "" } if lat.zero? && lng.zero?

    expires_in 1.hour, public: true
    render json: { address: reverse_geocode(lat, lng) }
  end

  private

  def parse_viewport
    lat = params[:lat].presence&.to_f
    lng = params[:lng].presence&.to_f
    zoom = params[:zoom].presence&.to_i
    bbox = parse_bbox(params[:bbox])

    return nil unless lat && lng

    { lat: lat, lng: lng, zoom: zoom, bbox: bbox }
  end

  def parse_bbox(raw)
    return nil if raw.blank?

    parts = raw.to_s.split(",").map(&:to_f)
    return nil unless parts.length == 4

    west, south, east, north = parts
    return nil if west >= east || south >= north

    { west: west, south: south, east: east, north: north }
  end
end
