# frozen_string_literal: true

require "base64"
require "zlib"
require "test_helper"

class McpPhotoLoaderTest < ActiveSupport::TestCase
  test "public_ip? blocks private, loopback, metadata, CGNAT, and IPv6-mapped local addresses" do
    blocked = %w[
      0.0.0.0
      10.0.0.5
      100.64.0.1
      127.0.0.1
      169.254.169.254
      172.16.1.1
      192.168.1.200
      ::1
      fc00::1
      fe80::1
      ::ffff:192.168.1.1
      ::ffff:127.0.0.1
      not-an-ip
    ]
    blocked.each do |ip|
      assert_not McpPhotoLoader.public_ip?(ip), "Expected #{ip} to be blocked"
    end

    assert McpPhotoLoader.public_ip?("93.184.216.34")
    assert McpPhotoLoader.public_ip?("2606:2800:220:1:248:1893:25c8:1946")
  end

  test "fetch_url rejects unsafe schemes, credentials, non-standard ports, and private IPs" do
    assert_match(/http\/https/i, McpPhotoLoader.fetch_url("file:///etc/passwd")[:error])
    assert_match(/credentials/i, McpPhotoLoader.fetch_url("https://user:pass@example.com/a.png")[:error])
    assert_match(/80 and 443/i, McpPhotoLoader.fetch_url("https://example.com:8080/a.png")[:error])
    assert_match(/blocked/i, McpPhotoLoader.fetch_url("http://192.168.1.1/a.png")[:error])
    assert_match(/blocked/i, McpPhotoLoader.fetch_url("http://127.0.0.1/a.png")[:error])
  end

  test "decode_base64 accepts raw PNG and data URI, rejects non-image and invalid base64" do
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
  end

  private

  def minimal_png
    chunk = ->(type, data) { t = type.b; d = data.b; [ d.bytesize ].pack("N") + t + d + [ Zlib.crc32(t + d) ].pack("N") }
    ihdr = [ 2, 2, 8, 2, 0, 0, 0 ].pack("N2C5")
    raw = ("\x00".b + "\x00\x88\xff".b * 2) * 2
    "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", ihdr) + chunk.call("IDAT", Zlib::Deflate.deflate(raw)) + chunk.call("IEND", "")
  end
end
