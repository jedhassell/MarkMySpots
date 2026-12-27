# frozen_string_literal: true

require "base64"
require "zlib"
require "test_helper"

class McpEndpointTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @original_geocoder = McpController.geocoder
    @original_photo_loader = McpController.photo_loader
  end

  teardown do
    McpController.geocoder = @original_geocoder
    McpController.photo_loader = @original_photo_loader
  end

  test "handles CORS preflight, GET 405, and DELETE 204" do
    process :options, "/mcp"
    assert_response :no_content
    assert_equal "*", response.headers["Access-Control-Allow-Origin"]
    assert_includes response.headers["Access-Control-Allow-Methods"], "POST"
    assert_includes response.headers["Cache-Control"], "no-store"

    get "/mcp"
    assert_response :method_not_allowed
    assert_equal "POST, DELETE, OPTIONS", response.headers["Allow"]
    body = JSON.parse(response.body)
    assert_equal(-32000, body.dig("error", "code"))

    delete "/mcp"
    assert_response :no_content
  end

  test "rejects malformed JSON and invalid JSON-RPC payloads" do
    post "/mcp", params: "{not json", headers: { "CONTENT_TYPE" => "application/json" }
    assert_response :bad_request
    assert_equal(-32700, JSON.parse(response.body).dig("error", "code"))

    post_mcp({ jsonrpc: "1.0", id: 1, method: "ping" })
    assert_response :success
    assert_equal(-32600, JSON.parse(response.body).dig("error", "code"))

    post_mcp([])
    assert_response :bad_request
    assert_equal(-32600, JSON.parse(response.body).dig("error", "code"))

    post_mcp({ jsonrpc: "2.0", id: 2, method: "does/not/exist" })
    assert_response :success
    assert_equal(-32601, JSON.parse(response.body).dig("error", "code"))

    post_mcp({ jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "nonexistent_tool", arguments: {} } })
    assert_response :success
    assert_equal(-32602, JSON.parse(response.body).dig("error", "code"))
  end

  test "negotiates protocol version on initialize and supports stateless lifecycle methods" do
    post_mcp({
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { protocolVersion: "2026-07-28", capabilities: {}, clientInfo: { name: "test", version: "1.0" } }
    })
    assert_response :success
    assert_equal "2026-07-28", response.headers["MCP-Protocol-Version"]
    body = JSON.parse(response.body)
    assert_equal "2026-07-28", body.dig("result", "protocolVersion")
    assert_equal "mark-my-spots", body.dig("result", "serverInfo", "name")
    assert body.dig("result", "capabilities", "tools")

    post_mcp({
      jsonrpc: "2.0",
      id: 2,
      method: "initialize",
      params: { protocolVersion: "1999-01-01" }
    })
    assert_equal "2025-06-18", JSON.parse(response.body).dig("result", "protocolVersion")

    post_mcp({ jsonrpc: "2.0", method: "notifications/initialized" })
    assert_response :accepted
    assert_empty response.body

    post_mcp({ jsonrpc: "2.0", id: 3, method: "server/discover" })
    assert_response :success
    assert_includes JSON.parse(response.body).dig("result", "supportedVersions"), "2026-07-28"

    post_mcp({ jsonrpc: "2.0", id: 4, method: "ping" })
    assert_equal({}, JSON.parse(response.body)["result"])

    post_mcp({ jsonrpc: "2.0", id: 5, method: "resources/list" })
    assert_equal([], JSON.parse(response.body).dig("result", "resources"))

    post_mcp({ jsonrpc: "2.0", id: 6, method: "prompts/list" })
    assert_equal([], JSON.parse(response.body).dig("result", "prompts"))
  end

  test "tools/list advertises all 7 tools with schemas and annotations" do
    post_mcp({ jsonrpc: "2.0", id: 1, method: "tools/list" })
    assert_response :success

    tools = JSON.parse(response.body).dig("result", "tools")
    names = tools.map { |t| t["name"] }
    assert_equal %w[create_map get_map update_map add_markers update_marker delete_marker search_places], names
    tools.each do |tool|
      assert tool["inputSchema"].is_a?(Hash)
      assert tool["annotations"].is_a?(Hash)
    end

    create_map_tool = tools.find { |t| t["name"] == "create_map" }
    add_markers_tool = tools.find { |t| t["name"] == "add_markers" }
    assert_equal %w[title latitude longitude], create_map_tool.dig("inputSchema", "properties", "markers", "items", "required")
    assert_equal %w[title latitude longitude], add_markers_tool.dig("inputSchema", "properties", "markers", "items", "required")
  end

  test "create_map creates map with initial markers, triggers email, keeps in_sitemap false, and omits edit_secret" do
    stub_geocoder do |query, _viewport|
      if query.include?("Tartine")
        [ { name: "Tartine Bakery", address: "600 Guerrero St, San Francisco, CA", latitude: 37.7615, longitude: -122.4241 } ]
      else
        []
      end
    end

    assert_enqueued_jobs 1, only: ActionMailer::MailDeliveryJob do
      data, is_error = call_tool("create_map", {
        title: "SF AI Picks",
        description: "Created by an assistant",
        basemap: "light",
        creator_email: "ai-user@example.com",
        edit_secret: "super-secret-mcp-key",
        markers: [
          {
            title: "Dolores Park",
            latitude: 37.7596,
            longitude: -122.4269,
            notes: "Sunny lawn.\n\nGreat city views.",
            color: "emerald",
            icon: "tree"
          },
          {
            title: "Tartine Bakery",
            address: "600 Guerrero St, San Francisco, CA",
            icon: "coffee"
          }
        ]
      })

      assert_equal false, is_error
      assert_equal "sf-ai-picks", data["slug"]
      assert_equal "http://www.example.com/sf-ai-picks", data["url"]
      assert_equal true, data["secret_protected"]
      assert_equal true, data["email_sent"]
      assert_equal 2, data["markers_created"]
      assert_not_includes JSON.generate(data), "super-secret-mcp-key"
      assert_not_includes JSON.generate(data), "?secret="
      assert_includes data["markers"].first["url"], "http://www.example.com/sf-ai-picks?spot="
      assert_equal "Tartine Bakery", data["markers"].second["title"]
      assert_in_delta 37.7615, data["markers"].second["latitude"], 0.0001
    end

    map = Map.find_by!(slug: "sf-ai-picks")
    assert_equal false, map.in_sitemap?
    assert map.authenticate_edit_secret("super-secret-mcp-key")
    assert_equal 2, map.markers.count
  end

  test "get_map accepts slug or full URL and enforces edit_secret on protected map mutations" do
    map = Map.create!(title: "Protected Guide", slug: "protected-guide", edit_secret: "correct-key")
    marker = map.markers.create!(title: "Spot A", latitude: 37.75, longitude: -122.41, content: "<p>Initial note</p>")

    data, is_error = call_tool("get_map", { slug: "http://www.example.com/protected-guide" })
    assert_equal false, is_error
    assert_equal "protected-guide", data["slug"]
    assert_equal 1, data["markers_count"]
    assert_equal "Initial note", data["markers"].first["notes"]
    assert_includes data["markers"].first["google_maps_url"], "google.com/maps"

    # Wrong/missing edit_secret rejected on mutations
    %w[update_map add_markers update_marker delete_marker].each do |tool|
      args = { slug: "protected-guide", edit_secret: "wrong-key", marker_id: marker.id, title: "Hack", markers: [ { title: "X", latitude: 1, longitude: 2 } ] }
      text, is_error = call_tool_raw(tool, args)
      assert_equal true, is_error, "Expected #{tool} to reject invalid edit_secret"
      assert_includes text, "Map Edit Key"
    end

    # Valid edit_secret allows update_map, add_markers, update_marker, delete_marker
    data, is_error = call_tool("update_map", {
      slug: "protected-guide",
      edit_secret: "correct-key",
      title: "Protected Guide v2",
      basemap: "dark"
    })
    assert_equal false, is_error
    assert_equal "Protected Guide v2", data["title"]
    assert_equal "dark", data["basemap"]

    data, is_error = call_tool("add_markers", {
      slug: "protected-guide",
      edit_secret: "correct-key",
      markers: [ { title: "Spot B", latitude: 37.76, longitude: -122.42 } ]
    })
    assert_equal false, is_error
    assert_equal 1, data["markers_created"]
    spot_b_id = data["markers"].first["id"]

    data, is_error = call_tool("update_marker", {
      slug: "protected-guide",
      edit_secret: "correct-key",
      marker_id: spot_b_id,
      title: "Spot B Updated",
      notes: "Escapes <script>alert(1)</script> safely."
    })
    assert_equal false, is_error
    assert_equal "Spot B Updated", data.dig("marker", "title")
    updated_marker = Marker.find(spot_b_id)
    assert_not_includes updated_marker.content.body.to_html, "<script>"

    data, is_error = call_tool("delete_marker", {
      slug: "protected-guide",
      edit_secret: "correct-key",
      marker_id: spot_b_id
    })
    assert_equal false, is_error
    assert_equal spot_b_id, data["deleted_marker_id"]
    assert_not Marker.exists?(spot_b_id)
  end

  test "search_places returns stubbed geocoder results and enforces min query length" do
    captured_viewport = nil
    stub_geocoder do |query, viewport|
      captured_viewport = viewport
      [ { name: "Golden Gate Park", address: "San Francisco, CA", latitude: 37.7694, longitude: -122.4862, in_view: false } ]
    end

    text, is_error = call_tool_raw("search_places", { query: "a" })
    assert_equal true, is_error
    assert_includes text, "at least 2 characters"

    data, is_error = call_tool("search_places", {
      query: "Golden Gate",
      near_latitude: 37.77,
      near_longitude: -122.42
    })
    assert_equal false, is_error
    assert_equal "Golden Gate Park", data["results"].first["name"]
    assert_in_delta 37.77, captured_viewport[:lat], 0.001
  end

  test "handles JSON-RPC batch arrays and reserves mcp slug" do
    post_mcp([
      { jsonrpc: "2.0", id: 1, method: "ping" },
      { jsonrpc: "2.0", method: "notifications/initialized" },
      { jsonrpc: "2.0", id: 2, method: "tools/list" }
    ])
    assert_response :success
    responses = JSON.parse(response.body)
    assert_equal 2, responses.size
    assert_equal [ 1, 2 ], responses.map { |r| r["id"] }

    map = Map.new(title: "MCP Test", slug: "mcp")
    assert_not map.valid?
    assert_includes map.errors[:slug], "is reserved"

    post maps_path, params: { map: { title: "MCP Hijack", slug: "mcp" } }
    assert_response :unprocessable_entity
  end

  test "create_map attaches remote photo_urls and reports non-fatal photo_warnings" do
    png_bytes = minimal_png
    stub_photo_loader do |url|
      if url.include?("good.png")
        { bytes: png_bytes, content_type: "image/png", filename: "good.png" }
      else
        { error: "HTTP 404" }
      end
    end

    data, is_error = call_tool("create_map", {
      title: "Photo MCP Map",
      markers: [
        {
          title: "Viewpoint",
          latitude: 37.8,
          longitude: -122.4,
          photo_urls: [
            "https://images.example.com/good.png",
            "https://images.example.com/missing.png"
          ]
        }
      ]
    })

    assert_equal false, is_error
    assert_equal 1, data["markers_created"]
    assert_equal 1, data["markers"].first["photos_count"]
    assert_equal 1, data["photo_warnings"].size
    assert_includes data["photo_warnings"].first, "HTTP 404"

    marker = Marker.find(data["markers"].first["id"])
    assert_equal 1, marker.photos.attachments.size
    assert_equal "good.png", marker.photos.first.filename.to_s
  end

  test "add_markers supports photos_base64 and prefers photo_urls when capped at 5" do
    png_bytes = minimal_png
    b64_uri = "data:image/png;base64,#{Base64.strict_encode64(png_bytes)}"
    fetched_urls = []

    stub_photo_loader do |url|
      fetched_urls << url
      { bytes: png_bytes, content_type: "image/png", filename: File.basename(url) }
    end

    map = Map.create!(title: "Upload Cap Map", slug: "upload-cap-map")
    data, is_error = call_tool("add_markers", {
      slug: map.slug,
      markers: [
        {
          title: "Base64 Only",
          latitude: 37.75,
          longitude: -122.41,
          photos_base64: [ { data: b64_uri, filename: "my-cafe.png" } ]
        },
        {
          title: "Prefer Remote",
          latitude: 37.76,
          longitude: -122.42,
          photo_urls: (1..4).map { |i| "https://images.example.com/r#{i}.png" },
          photos_base64: [
            { data: b64_uri, filename: "b1.png" },
            { data: b64_uri, filename: "b2.png" }
          ]
        }
      ]
    })

    assert_equal false, is_error
    assert_equal 4, fetched_urls.size
    base64_marker = data["markers"].find { |m| m["title"] == "Base64 Only" }
    prefer_marker = data["markers"].find { |m| m["title"] == "Prefer Remote" }
    assert_equal 1, base64_marker["photos_count"]
    assert_equal 5, prefer_marker["photos_count"]
    assert_equal 1, data["photo_warnings"].size
    assert_includes data["photo_warnings"].first, "max 5"

    attached_names = Marker.find(prefer_marker["id"]).photos.map { |p| p.filename.to_s }
    assert_equal %w[r1.png r2.png r3.png r4.png b1.png], attached_names
  end

  test "update_marker attaches photos with edit_secret check and get_map exposes photos_count" do
    png_bytes = minimal_png
    stub_photo_loader do |_url|
      { bytes: png_bytes, content_type: "image/png", filename: "added.png" }
    end

    map = Map.create!(title: "Locked Photo Map", slug: "locked-photo-map", edit_secret: "key-123")
    marker = map.markers.create!(title: "Pier", latitude: 37.81, longitude: -122.41)

    text, is_error = call_tool_raw("update_marker", {
      slug: map.slug,
      marker_id: marker.id,
      photo_urls: [ "https://images.example.com/added.png" ]
    })
    assert_equal true, is_error
    assert_includes text, "Map Edit Key"

    data, is_error = call_tool("update_marker", {
      slug: map.slug,
      marker_id: marker.id,
      edit_secret: "key-123",
      photo_urls: [ "https://images.example.com/added.png" ]
    })
    assert_equal false, is_error
    assert_equal 1, data.dig("marker", "photos_count")

    map_data, is_error = call_tool("get_map", { slug: map.slug })
    assert_equal false, is_error
    assert_equal 1, map_data["markers"].first["photos_count"]
  end

  test "time budget preserves explicit-coordinate markers and skips geocoding and remote photo fetches" do
    geocode_calls = 0
    photo_calls = 0

    fake_geocoder = Object.new
    fake_geocoder.define_singleton_method(:search_places) do |_q, viewport: nil, limit: 6|
      geocode_calls += 1
      []
    end

    fake_loader = Object.new
    fake_loader.define_singleton_method(:fetch_url) do |_url|
      photo_calls += 1
      { error: "should not be called" }
    end

    server = McpServer.new(
      base_url: "http://www.example.com",
      geocoder: fake_geocoder,
      photo_loader: fake_loader,
      time_budget: 0
    )

    resp, = server.handle_message({
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "tools/call",
      "params" => {
        "name" => "create_map",
        "arguments" => {
          "title" => "Budget Test Map",
          "markers" => [
            {
              "title" => "Known Coords",
              "latitude" => 37.76,
              "longitude" => -122.42,
              "photo_urls" => [ "https://images.example.com/slow.png" ]
            },
            {
              "title" => "Needs Geocode",
              "address" => "123 Main St, San Francisco, CA"
            }
          ]
        }
      }
    })

    result = resp.dig(:result)
    assert_equal false, result[:isError]
    data = JSON.parse(result.dig(:content, 0, :text))
    assert_equal 1, data["markers_created"]
    assert_equal "Known Coords", data["markers"].first["title"]
    assert_equal 1, data["failed_markers"].size
    assert_includes data["failed_markers"].first["error"], "time budget"
    assert_equal 1, data["photo_warnings"].size
    assert_includes data["photo_warnings"].first, "time budget"
    assert_equal 0, geocode_calls
    assert_equal 0, photo_calls
  end

  test "geocode_spot tries at most 2 queries, strips unit numbers, and orders street addresses first" do
    queries = []
    fake_geocoder = Object.new
    fake_geocoder.define_singleton_method(:search_places) do |query, viewport: nil, limit: 1|
      queries << query
      []
    end

    server = McpServer.new(base_url: "http://www.example.com", geocoder: fake_geocoder)
    assert_nil server.send(:geocode_spot, "Tartine Bakery", "600 Guerrero St #201, SF", nil)
    assert_equal [ "600 Guerrero St, SF", "Tartine Bakery, 600 Guerrero St, SF" ], queries

    queries.clear
    assert_nil server.send(:geocode_spot, "Tartine Bakery", "Mission District, SF", nil)
    assert_equal [ "Tartine Bakery, Mission District, SF", "Mission District, SF" ], queries
  end

  private

  def post_mcp(payload)
    post "/mcp", params: JSON.generate(payload), headers: { "CONTENT_TYPE" => "application/json" }
  end

  def call_tool_raw(name, args)
    post_mcp({
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: { name: name, arguments: args }
    })
    assert_response :success
    result = JSON.parse(response.body)["result"]
    [ result.dig("content", 0, "text"), result["isError"] ]
  end

  def call_tool(name, args)
    text, is_error = call_tool_raw(name, args)
    [ JSON.parse(text), is_error ]
  end

  def stub_geocoder(&block)
    fake = Object.new
    fake.define_singleton_method(:search_places) do |query, viewport: nil, limit: 6|
      Array(block.call(query, viewport)).first(limit)
    end
    McpController.geocoder = fake
  end

  def stub_photo_loader(&block)
    fake = Object.new
    fake.define_singleton_method(:fetch_url) do |url|
      block.call(url)
    end
    fake.define_singleton_method(:decode_base64) do |entry, fallback_name: "photo"|
      McpPhotoLoader.decode_base64(entry, fallback_name: fallback_name)
    end
    McpController.photo_loader = fake
  end

  def minimal_png
    chunk = ->(type, data) { t = type.b; d = data.b; [ d.bytesize ].pack("N") + t + d + [ Zlib.crc32(t + d) ].pack("N") }
    ihdr = [ 2, 2, 8, 2, 0, 0, 0 ].pack("N2C5")
    raw = ("\x00".b + "\x00\x88\xff".b * 2) * 2
    "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", ihdr) + chunk.call("IDAT", Zlib::Deflate.deflate(raw)) + chunk.call("IEND", "")
  end
end
