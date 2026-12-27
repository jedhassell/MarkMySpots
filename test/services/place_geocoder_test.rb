# frozen_string_literal: true

require "test_helper"

class PlaceGeocoderTest < ActiveSupport::TestCase
  test "photon circuit-breaker skips second photon call, falls back to nominatim, and remembers cooldown" do
    cache = ActiveSupport::Cache::MemoryStore.new
    calls = []
    geocoder = build_geocoder(cache) do |uri|
      calls << uri.host
      if uri.host == PlaceGeocoder::PHOTON_HOST
        geocoder.send(:mark_photon_unavailable!)
        nil
      else
        [ { "name" => "Tartine Bakery", "display_name" => "Tartine Bakery, 600 Guerrero St, San Francisco, CA", "lat" => "37.7615", "lon" => "-122.4241" } ]
      end
    end

    viewport = { lat: 37.76, lng: -122.42, zoom: 13, bbox: nil }
    first = geocoder.search_places("Tartine Bakery", viewport: viewport, limit: 1)
    assert_equal "Tartine Bakery", first.first[:name]
    assert_equal [ "photon.komoot.io", "nominatim.openstreetmap.org" ], calls

    # A different query during cooldown skips Photon entirely and goes straight to Nominatim
    calls.clear
    second = geocoder.search_places("Dolores Park", viewport: viewport, limit: 1)
    assert_equal "Tartine Bakery", second.first[:name]
    assert_equal [ "nominatim.openstreetmap.org" ], calls
  end

  test "search_places and reverse_geocode cache non-empty results and do not cache empty results" do
    cache = ActiveSupport::Cache::MemoryStore.new
    fetch_count = 0
    return_empty = true

    geocoder = build_geocoder(cache) do |uri|
      fetch_count += 1
      if return_empty
        uri.host == PlaceGeocoder::PHOTON_HOST ? { "features" => [] } : []
      elsif uri.path.include?("reverse")
        { "address" => { "house_number" => "600", "road" => "Guerrero St", "city" => "San Francisco", "state" => "CA", "country" => "USA" } }
      else
        {
          "features" => [
            {
              "geometry" => { "coordinates" => [ -122.4241, 37.7615 ] },
              "properties" => { "name" => "Tartine Bakery", "city" => "San Francisco", "state" => "CA" }
            }
          ]
        }
      end
    end

    assert_equal [], geocoder.search_places("Nowhereville")
    assert_equal 2, fetch_count

    return_empty = false
    results1 = geocoder.search_places("Nowhereville")
    assert_equal 1, results1.size
    count_after_miss = fetch_count

    results2 = geocoder.search_places("nowhereville")
    assert_equal results1, results2
    assert_equal count_after_miss, fetch_count

    addr1 = geocoder.reverse_geocode(37.7615, -122.4241)
    assert_includes addr1, "Guerrero St"
    count_after_rev = fetch_count

    addr2 = geocoder.reverse_geocode(37.7615, -122.4241)
    assert_equal addr1, addr2
    assert_equal count_after_rev, fetch_count
  end

  private

  def build_geocoder(cache, &fetcher)
    obj = Object.new
    obj.extend(PlaceGeocoder)
    obj.define_singleton_method(:geocode_cache) { cache }
    obj.define_singleton_method(:fetch_json) { |uri| fetcher.call(uri) }
    obj
  end
end
