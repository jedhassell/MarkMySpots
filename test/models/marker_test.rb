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

  private

  def minimal_png
    chunk = ->(type, data) { t = type.b; d = data.b; [ d.bytesize ].pack("N") + t + d + [ Zlib.crc32(t + d) ].pack("N") }
    ihdr = [ 2, 2, 8, 2, 0, 0, 0 ].pack("N2C5")
    raw = ("\x00".b + "\xff\x00\x00".b * 2) * 2
    "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", ihdr) + chunk.call("IDAT", Zlib::Deflate.deflate(raw)) + chunk.call("IEND", "")
  end
end
