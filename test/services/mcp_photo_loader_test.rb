# frozen_string_literal: true

require "base64"
require "zlib"
require "test_helper"

class McpPhotoLoaderTest < ActiveSupport::TestCase
  test "decode_base64 accepts raw PNG and data URI, rejects non-image, blank, non-hash, and invalid base64" do
    png_bytes = minimal_png
    raw_b64 = Base64.strict_encode64(png_bytes)

    raw_result = McpPhotoLoader.decode_base64({ "data" => raw_b64, "filename" => "My Spot!.jpg" })
    assert_equal "image/png", raw_result[:content_type]
    assert_equal "my-spot.png", raw_result[:filename]
    assert_equal png_bytes, raw_result[:bytes]

    uri_result = McpPhotoLoader.decode_base64({ "data" => "data:image/png;base64,#{raw_b64}" }, fallback_name: "tartine")
    assert_equal "image/png", uri_result[:content_type]
    assert_equal "tartine.png", uri_result[:filename]

    html_b64 = Base64.strict_encode64("<html><body>#{'a' * 100}</body></html>")
    assert_match(/unsupported/i, McpPhotoLoader.decode_base64({ "data" => html_b64 })[:error])
    assert_match(/invalid base64/i, McpPhotoLoader.decode_base64({ "data" => "!!!not-base64!!!" })[:error])
    assert_match(/blank/i, McpPhotoLoader.decode_base64({ "data" => "   " })[:error])
    assert_match(/object/i, McpPhotoLoader.decode_base64("not-a-hash")[:error])
  end

  test "decode_base64 scales down oversized opaque image to max 1600px JPEG" do
    large_jpg = Vips::Image.black(2400, 1200, bands: 3).write_to_buffer(".jpg", Q: 90).b
    result = McpPhotoLoader.decode_base64({
      "data" => Base64.strict_encode64(large_jpg),
      "filename" => "panorama.jpeg"
    })

    assert_equal "image/jpeg", result[:content_type]
    assert_equal "panorama.jpg", result[:filename]
    resized = Vips::Image.new_from_buffer(result[:bytes], "")
    assert_equal 1600, resized.width
    assert_equal 800, resized.height
  end

  test "decode_base64 scales down oversized transparent PNG to max 1600px WebP" do
    large_png = Vips::Image.black(2000, 1000, bands: 4).write_to_buffer(".png").b
    result = McpPhotoLoader.decode_base64({
      "data" => Base64.strict_encode64(large_png),
      "filename" => "overlay.png"
    })

    assert_equal "image/webp", result[:content_type]
    assert_equal "overlay.webp", result[:filename]
    resized = Vips::Image.new_from_buffer(result[:bytes], "")
    assert_equal 1600, resized.width
    assert_equal 800, resized.height
  end

  test "decode_base64 leaves GIF untouched without re-encoding" do
    gif_bytes = "GIF89a".b + ("\x00".b * 64)
    result = McpPhotoLoader.decode_base64({
      "data" => Base64.strict_encode64(gif_bytes),
      "filename" => "animated.gif"
    })

    assert_equal "image/gif", result[:content_type]
    assert_equal "animated.gif", result[:filename]
    assert_equal gif_bytes, result[:bytes]
  end

  private

  def minimal_png
    chunk = ->(type, data) { t = type.b; d = data.b; [ d.bytesize ].pack("N") + t + d + [ Zlib.crc32(t + d) ].pack("N") }
    ihdr = [ 2, 2, 8, 2, 0, 0, 0 ].pack("N2C5")
    raw = ("\x00".b + "\x00\x88\xff".b * 2) * 2
    "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", ihdr) + chunk.call("IDAT", Zlib::Deflate.deflate(raw)) + chunk.call("IEND", "")
  end
end
