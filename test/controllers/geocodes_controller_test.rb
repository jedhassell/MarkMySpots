require "test_helper"

class GeocodesControllerTest < ActionDispatch::IntegrationTest
  test "returns empty array for queries shorter than 2 characters" do
    get geocode_search_path(q: "a"), as: :json
    assert_response :success
    assert_equal [], JSON.parse(response.body)
  end

  test "returns empty address when reverse coordinates are zero" do
    get geocode_reverse_path(lat: 0, lng: 0), as: :json
    assert_response :success
    assert_equal({ "address" => "" }, JSON.parse(response.body))
  end

  test "prioritizes in-viewport matches and deduplicates results" do
    controller = GeocodesController.new
    bbox = { west: -122.52, south: 37.70, east: -122.35, north: 37.82 }

    sample = [
      { name: "Dolores Drive", address: "Lafayette, CA", latitude: 37.89, longitude: -122.12, in_view: false },
      { name: "Dolores Park", address: "San Francisco, CA", latitude: 37.7596, longitude: -122.4269, in_view: true },
      { name: "Dolores Park", address: "San Francisco, CA", latitude: 37.7597, longitude: -122.4268, in_view: true }
    ]

    in_view, outside = controller.send(:partition_by_viewport, sample, bbox)
    ordered = controller.send(:deduplicate_results, in_view + outside)

    assert_equal 2, ordered.size
    assert_equal "Dolores Park", ordered.first[:name]
    assert_equal true, ordered.first[:in_view]
    assert_equal "Dolores Drive", ordered.second[:name]
  end

  test "keeps nearby biased photon results even when none fall inside viewport bbox" do
    controller = GeocodesController.new
    viewport = {
      lat: 37.906,
      lng: -122.545,
      zoom: 15,
      bbox: { west: -122.56, south: 37.90, east: -122.53, north: 37.91 }
    }
    calls = []
    nearby = [
      { name: "McDonald's", address: "Mill Valley, CA", latitude: 37.8907, longitude: -122.5161, in_view: false },
      { name: "McDonald's", address: "San Rafael, CA", latitude: 37.9760, longitude: -122.5470, in_view: false }
    ]

    controller.define_singleton_method(:search_photon) do |_q, viewport:, limit: 8|
      calls << { viewport: viewport, limit: limit }
      viewport ? nearby : [ { name: "McDonald's", address: "London, UK", latitude: 51.5, longitude: -0.1, in_view: false } ]
    end

    results = controller.send(:search_photon_scoped, "mcdonalds", viewport)
    assert_equal 1, calls.size
    assert_equal [ "Mill Valley, CA", "San Rafael, CA" ], results.map { |r| r[:address] }

    # Falls back to global only when biased search returns nothing
    controller.define_singleton_method(:search_photon) do |_q, viewport:, limit: 8|
      calls << { viewport: viewport, limit: limit }
      viewport ? [] : [ { name: "Eiffel Tower", address: "Paris, France", latitude: 48.858, longitude: 2.294, in_view: false } ]
    end

    fallback = controller.send(:search_photon_scoped, "Eiffel Tower", viewport)
    assert_equal 3, calls.size
    assert_nil calls.last[:viewport]
    assert_equal [ "Eiffel Tower" ], fallback.map { |r| r[:name] }
  end

  test "search_photon sends lang=en, location_bias_scale=0.5, and clamps high zoom to 13" do
    controller = GeocodesController.new
    captured_uri = nil
    controller.define_singleton_method(:fetch_json) do |uri|
      captured_uri = uri
      { "features" => [] }
    end

    viewport = { lat: 37.906, lng: -122.545, zoom: 17, bbox: nil }
    controller.send(:search_photon, "mcdonalds", viewport: viewport, limit: 12)

    params = URI.decode_www_form(captured_uri.query).to_h
    assert_equal "en", params["lang"]
    assert_equal "0.5", params["location_bias_scale"]
    assert_equal "13", params["zoom"]
  end

  test "search_nominatim keeps in_view first and sorts outside results by distance to viewport" do
    controller = GeocodesController.new
    viewport = {
      lat: 37.906,
      lng: -122.545,
      zoom: 14,
      bbox: { west: -122.56, south: 37.90, east: -122.53, north: 37.91 }
    }

    controller.define_singleton_method(:fetch_json) do |_uri|
      [
        { "name" => "Far UK Spot", "display_name" => "Far UK Spot, London, UK", "lat" => "51.5074", "lon" => "-0.1278" },
        { "name" => "Nearby Spot", "display_name" => "Nearby Spot, San Rafael, CA", "lat" => "37.9735", "lon" => "-122.5311" },
        { "name" => "In View Spot", "display_name" => "In View Spot, Mill Valley, CA", "lat" => "37.9060", "lon" => "-122.5450" }
      ]
    end

    results = controller.send(:search_nominatim, "spot", viewport)
    assert_equal [ "In View Spot", "Nearby Spot", "Far UK Spot" ], results.map { |r| r[:name] }
  end
end
