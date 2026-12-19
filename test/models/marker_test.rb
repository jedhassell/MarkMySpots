require "test_helper"
require "zlib"

class MarkerTest < ActiveSupport::TestCase
  setup do
    @map = Map.create!(title: "Test Map", slug: "test-map-markers")
  end

  test "saves marker with Action Text rich content and PNG photo" do
    marker = @map.markers.create!(
      title: "Golden Gate Overlook",
      address: "Presidio, SF",
      latitude: 37.801291,
      longitude: -122.478599,
      color: "coral",
      icon: "camera",
      content: "<h1>Sunset spot</h1><p>Bring a <strong>jacket</strong>!</p>"
    )

    marker.photos.attach(
      io: StringIO.new(minimal_png),
      filename: "view.png",
      content_type: "image/png"
    )

    assert marker.valid?
    assert marker.photos.attached?
    assert_includes marker.plain_excerpt, "Sunset spot"
    assert_includes marker.plain_excerpt, "Bring a jacket!"
  end

  test "rejects non-image attachments" do
    marker = @map.markers.new(
      title: "Bad File Spot",
      latitude: 37.77,
      longitude: -122.42
    )
    marker.photos.attach(
      io: StringIO.new("not an image"),
      filename: "notes.txt",
      content_type: "text/plain"
    )

    assert_not marker.valid?
    assert_includes marker.errors[:photos].join, "PNG, JPEG, WebP, or GIF"
  end

  test "validates coordinate bounds" do
    marker = @map.markers.new(title: "Mars", latitude: 120, longitude: -200)
    assert_not marker.valid?
    assert marker.errors[:latitude].any?
    assert marker.errors[:longitude].any?
  end

  test "builds google_maps_url from title and address with coordinate fallback" do
    named_place = @map.markers.new(
      title: "Parliament Brewing Company",
      address: "5865 Labath Ave, Rohnert Park, CA",
      latitude: 38.353401,
      longitude: -122.721984
    )
    assert_equal(
      "https://www.google.com/maps/search/?api=1&query=Parliament+Brewing+Company%2C+5865+Labath+Ave%2C+Rohnert+Park%2C+CA",
      named_place.google_maps_url
    )

    street_named = @map.markers.new(
      title: "5865 Labath Ave",
      address: "5865 labath ave, Rohnert Park, CA",
      latitude: 38.353401,
      longitude: -122.721984
    )
    assert_equal(
      "https://www.google.com/maps/search/?api=1&query=5865+labath+ave%2C+Rohnert+Park%2C+CA",
      street_named.google_maps_url
    )

    bare_pin = @map.markers.new(
      title: "Scenic Bench",
      address: "",
      latitude: 38.353401,
      longitude: -122.721984
    )
    assert_equal(
      "https://www.google.com/maps/search/?api=1&query=38.353401%2C-122.721984",
      bare_pin.google_maps_url
    )

    street_only = @map.markers.new(
      title: "Golden Gate Overlook",
      address: "Langdon Ct, Presidio, San Francisco, CA",
      latitude: 37.801291,
      longitude: -122.478599
    )
    assert_equal(
      "https://www.google.com/maps/search/?api=1&query=Golden+Gate+Overlook%2C+Langdon+Ct%2C+Presidio%2C+San+Francisco%2C+CA",
      street_only.google_maps_url
    )

    vague_addresses = [
      "United States",
      "California, United States",
      "16 minute bike ride from station"
    ]
    vague_addresses.each do |vague|
      spot = @map.markers.new(
        title: "Random Pin",
        address: vague,
        latitude: 38.372886,
        longitude: -123.202057
      )
      assert_equal(
        "https://www.google.com/maps/search/?api=1&query=38.372886%2C-123.202057",
        spot.google_maps_url,
        "Expected coordinate fallback for vague address #{vague.inspect}"
      )
    end
  end

  test "touches parent map updated_at when markers change" do
    old_time = 1.day.ago.change(usec: 0)
    @map.update_column(:updated_at, old_time)

    marker = @map.markers.create!(title: "Fresh Spot", latitude: 37.76, longitude: -122.42)
    assert @map.reload.updated_at > old_time

    @map.update_column(:updated_at, old_time)
    marker.update!(title: "Renamed Spot")
    assert @map.reload.updated_at > old_time
  end

  private

  def minimal_png
    chunk = ->(type, data) { t = type.b; d = data.b; [ d.bytesize ].pack("N") + t + d + [ Zlib.crc32(t + d) ].pack("N") }
    ihdr = [ 2, 2, 8, 2, 0, 0, 0 ].pack("N2C5")
    raw = ("\x00".b + "\xff\x00\x00".b * 2) * 2
    "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", ihdr) + chunk.call("IDAT", Zlib::Deflate.deflate(raw)) + chunk.call("IEND", "")
  end
end
