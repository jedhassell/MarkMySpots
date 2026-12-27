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

  test "strip_unit_number strips suite and unit numbers without mangling place names" do
    assert_equal "8370 W 3rd St, Los Angeles, CA 90048", PlaceGeocoder.strip_unit_number("8370 W 3rd St #116, Los Angeles, CA 90048")
    assert_equal "600 Guerrero St, San Francisco, CA", PlaceGeocoder.strip_unit_number("600 Guerrero St, Ste. 201, San Francisco, CA")
    assert_equal "100 Main St, Los Angeles, CA", PlaceGeocoder.strip_unit_number("100 Main St, Suite B, Los Angeles, CA")
    assert_equal "500 Spring St, Los Angeles, CA", PlaceGeocoder.strip_unit_number("500 Spring St, Unit A80, Los Angeles, CA")
    assert_equal "450 Broadway, Los Angeles, CA", PlaceGeocoder.strip_unit_number("450 Broadway #C9, Los Angeles, CA")

    assert_equal "#1 Pho", PlaceGeocoder.strip_unit_number("#1 Pho")
    assert_equal "123 Floor St, Los Angeles, CA", PlaceGeocoder.strip_unit_number("123 Floor St, Los Angeles, CA")
    assert_equal "600 Guerrero St, San Francisco, CA", PlaceGeocoder.strip_unit_number("600 Guerrero St, San Francisco, CA")
  end

  test "falls back to US Census for street addresses and respects nominatim cooldown" do
    cache = ActiveSupport::Cache::MemoryStore.new
    calls = []
    geocoder = build_geocoder(cache) do |uri|
      calls << uri.host
      case uri.host
      when PlaceGeocoder::PHOTON_HOST
        geocoder.send(:mark_photon_unavailable!)
        nil
      when PlaceGeocoder::NOMINATIM_HOST
        geocoder.send(:mark_nominatim_unavailable!)
        nil
      when PlaceGeocoder::US_CENSUS_HOST
        {
          "result" => {
            "addressMatches" => [
              {
                "matchedAddress" => "8370 W 3RD ST, LOS ANGELES, CA, 90048",
                "coordinates" => { "x" => -118.372392, "y" => 34.072871 }
              }
            ]
          }
        }
      end
    end

    first = geocoder.search_places("8370 W 3rd St #116, Los Angeles, CA 90048", limit: 1)
    assert_equal 1, first.size
    assert_equal "8370 W 3RD ST", first.first[:name]
    assert_equal "LOS ANGELES, CA, 90048", first.first[:address]
    assert_in_delta 34.072871, first.first[:latitude], 0.0001
    assert_in_delta(-118.372392, first.first[:longitude], 0.0001)
    assert_equal [ PlaceGeocoder::PHOTON_HOST, PlaceGeocoder::NOMINATIM_HOST, PlaceGeocoder::US_CENSUS_HOST ], calls

    # Subsequent street address query during Photon + Nominatim cooldown goes straight to US Census
    calls.clear
    second = geocoder.search_places("600 Guerrero St, San Francisco, CA 94110", limit: 1)
    assert_equal 1, second.size
    assert_equal [ PlaceGeocoder::US_CENSUS_HOST ], calls

    # Non-street queries skip US Census as well
    calls.clear
    assert_equal [], geocoder.search_places("Dolores Park", limit: 1)
    assert_equal [], calls

    # reverse_geocode skips Nominatim during cooldown
    assert_equal "", geocoder.reverse_geocode(34.072871, -118.372392)
    assert_equal [], calls
  end

  test "fetch_json logs non-2xx HTTP status and trips nominatim cooldown on 429 or 403" do
    [ 429, 403 ].each do |status|
      cache = ActiveSupport::Cache::MemoryStore.new
      obj = Object.new
      obj.extend(PlaceGeocoder)
      obj.define_singleton_method(:geocode_cache) { cache }

      fake_response = Object.new
      fake_response.define_singleton_method(:is_a?) { |klass| klass == Net::HTTPSuccess ? false : super(klass) }
      fake_response.define_singleton_method(:code) { status.to_s }

      fake_http = Object.new
      fake_http.define_singleton_method(:use_ssl=) { |_v| }
      fake_http.define_singleton_method(:open_timeout=) { |_v| }
      fake_http.define_singleton_method(:read_timeout=) { |_v| }
      fake_http.define_singleton_method(:request) { |_req| fake_response }

      warnings = []
      original_logger = Rails.logger
      fake_logger = Object.new
      fake_logger.define_singleton_method(:warn) { |msg| warnings << msg }

      uri = URI("https://#{PlaceGeocoder::NOMINATIM_HOST}/search?q=test")
      original_new = Net::HTTP.method(:new)
      Net::HTTP.define_singleton_method(:new) { |_host, _port| fake_http }
      Rails.logger = fake_logger
      begin
        assert_nil obj.send(:fetch_json, uri)
      ensure
        Net::HTTP.define_singleton_method(:new, original_new)
        Rails.logger = original_logger
      end

      assert obj.send(:nominatim_unavailable?), "Expected HTTP #{status} to trigger nominatim cooldown"
      assert_includes warnings.join("\n"), "Geocode HTTP #{status} (#{PlaceGeocoder::NOMINATIM_HOST})"
    end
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
