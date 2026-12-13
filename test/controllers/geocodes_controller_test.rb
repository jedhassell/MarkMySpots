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
end
