require "test_helper"
require "zlib"

class MapsAndMarkersFlowTest < ActionDispatch::IntegrationTest
  test "full zero-login map creation, secret lock/unlock, magic link, rich text & photo marker workflow" do
    # 1. Landing page renders cleanly
    get root_path
    assert_response :success
    assert_select "h1", /no account required/i

    # 2. Create a secret-protected map -> auto-unlocks creator session & flashes one-time secret
    post maps_path, params: {
      map: {
        title: "Pacific Coast Road Trip",
        slug: "pacific-road-trip",
        description: "Stops along Highway 1",
        edit_secret: "coastal-breeze-2026"
      }
    }
    assert_redirected_to map_path("pacific-road-trip")
    follow_redirect!
    assert_response :success
    assert_not_includes response.body, "Your map is ready"
    assert_includes response.body, "Add Spot"

    map = Map.find_by!(slug: "pacific-road-trip")
    assert_equal 1, map.reload.views_count

    # 3. Create a marker with Action Text rich content + uploaded PNG photo via Turbo Stream
    png_file = Rack::Test::UploadedFile.new(StringIO.new(minimal_png), "image/png", true, original_filename: "bixby.png")
    assert_difference -> { map.markers.count }, 1 do
      post map_markers_path(map.slug),
        params: {
          marker: {
            title: "Bixby Creek Bridge",
            address: "Highway 1, Big Sur, CA",
            latitude: 36.3714,
            longitude: -121.9017,
            color: "sky",
            icon: "camera",
            content: "<div><strong>Iconic Big Sur overlook.</strong> Park on the north turnout.</div>",
            photos: [ png_file ]
          }
        },
        as: :turbo_stream
    end
    assert_response :success
    assert_includes response.body, "Bixby Creek Bridge"
    assert_includes response.body, "Iconic Big Sur overlook."

    marker = map.markers.last
    assert marker.photos.attached?

    # 4. Move marker coordinates via PATCH /move
    patch move_map_marker_path(map.slug, marker),
      params: { latitude: 36.3720, longitude: -121.9020 },
      as: :json
    assert_response :success
    assert_in_delta 36.3720, marker.reload.latitude.to_f, 0.0001

    # 5. Lock session -> read-only mode blocks edits
    delete lock_map_path(map.slug)
    assert_redirected_to map_path(map.slug)
    follow_redirect!
    assert_includes response.body, "Unlock to edit"

    post map_markers_path(map.slug),
      params: { marker: { title: "Unauthorized Pin", latitude: 36.0, longitude: -121.0 } },
      as: :turbo_stream
    assert_response :forbidden

    patch move_map_marker_path(map.slug, marker),
      params: { latitude: 0, longitude: 0 },
      as: :json
    assert_response :forbidden

    # 6. Unlock via Magic Edit Link (?secret=...) -> unlocks & strips secret via redirect
    get map_path(map.slug, secret: "coastal-breeze-2026")
    assert_redirected_to map_path(map.slug)
    follow_redirect!
    assert_includes response.body, "Add Spot"

    # 7. Update & Delete marker now that session is unlocked
    patch map_marker_path(map.slug, marker),
      params: {
        marker: {
          title: "Bixby Creek Bridge (Updated)",
          content: "<div>Updated rich notes with <a href='https://example.com'>guide link</a>.</div>"
        }
      },
      as: :turbo_stream
    assert_response :success
    assert_equal "Bixby Creek Bridge (Updated)", marker.reload.title

    assert_difference -> { map.markers.count }, -1 do
      delete map_marker_path(map.slug, marker), as: :turbo_stream
    end
    assert_response :success
  end

  test "open map without secret allows anyone to add markers immediately" do
    post maps_path, params: { map: { title: "Open Neighborhood Map", slug: "open-hood", edit_secret: "" } }
    assert_redirected_to map_path("open-hood")

    post map_markers_path("open-hood"),
      params: { marker: { title: "Corner Cafe", latitude: 37.76, longitude: -122.42 } },
      as: :turbo_stream
    assert_response :success
    assert_equal 1, Map.find_by!(slug: "open-hood").markers.count
  end

  test "map settings update, inline Action Text image attachment, photo removal, and legacy redirect" do
    post maps_path, params: { map: { title: "Photo Map", slug: "photo-map", edit_secret: "secret-1" } }
    map = Map.find_by!(slug: "photo-map")

    # Previously shared /m/:slug links redirect cleanly to /:slug
    assert_equal "/photo-map", map_path("photo-map")
    get "/m/photo-map"
    assert_redirected_to map_path("photo-map")

    # Attach an inline image blob directly inside Action Text rich content
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new(minimal_png),
      filename: "inline_pic.png",
      content_type: "image/png"
    )
    rich_html = "<div>Look at this view: <action-text-attachment sgid=\"#{blob.attachable_sgid}\"></action-text-attachment></div>"
    gallery_png = Rack::Test::UploadedFile.new(StringIO.new(minimal_png), "image/png", true, original_filename: "gallery.png")

    post map_markers_path(map.slug),
      params: {
        marker: {
          title: "Viewpoint With Inline Image",
          latitude: 37.8,
          longitude: -122.4,
          content: rich_html,
          photos: [ gallery_png ]
        }
      },
      as: :turbo_stream
    assert_response :success
    marker = map.markers.last
    assert_equal 1, marker.content.embeds.size
    assert_equal 1, marker.photos.size

    # Verify marker detail renders both inline Action Text image and gallery photo
    get map_marker_path(map.slug, marker)
    assert_response :success
    assert_includes response.body, "inline_pic.png"
    assert_includes response.body, "gallery.png"

    # Remove gallery photo during update
    photo_id = marker.photos.attachments.first.id
    patch map_marker_path(map.slug, marker),
      params: {
        marker: { title: "Viewpoint Updated" },
        remove_photo_ids: [ photo_id ]
      },
      as: :turbo_stream
    assert_response :success
    assert_equal 0, marker.reload.photos.count

    # Update map settings (title, basemap, rotate secret)
    patch map_path(map.slug), params: {
      map: { title: "Photo Map v2", basemap: "dark", edit_secret: "secret-2" }
    }
    assert_redirected_to map_path(map.slug)
    assert_equal "Photo Map v2", map.reload.title
    assert_equal "dark", map.basemap
    assert map.authenticate_edit_secret("secret-2")
    assert_not map.authenticate_edit_secret("secret-1")
  end

  test "serves Open Graph preview tags to Apple iMessage LinkPresentation crawler" do
    imessage_ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_1) AppleWebKit/601.2.4 (KHTML, like Gecko) Version/9.0.1 Safari/601.2.4 facebookexternalhit/1.1 Facebot Twitterbot/1.0"
    get root_path, headers: { "HTTP_USER_AGENT" => imessage_ua }
    assert_response :success
    assert_includes response.body, 'property="og:image" content="http://www.example.com/og-preview-sf.jpg"'
    assert_includes response.body, 'property="og:title"'

    map = Map.create!(title: "OG Photo Map", slug: "og-photo-map")
    marker = map.markers.create!(title: "Scenic Overlook", latitude: 37.8, longitude: -122.4)
    marker.photos.attach(io: StringIO.new(minimal_png), filename: "cover.png", content_type: "image/png")

    get map_path(map.slug), headers: { "HTTP_USER_AGENT" => imessage_ua }
    assert_response :success
    assert_match %r{property="og:image" content="http://www\.example\.com/og-photo-map/preview\.jpg\?v=[a-f0-9]+"}, response.body
  end

  test "rejects invalid edit secrets and redirects unknown map slugs cleanly" do
    map = Map.create!(title: "Locked Guide", slug: "locked-guide", edit_secret: "right-secret")

    # Wrong secret via POST unlock keeps map locked
    post unlock_map_path(map.slug), params: { edit_secret: "wrong-secret" }
    assert_redirected_to map_path(map.slug)
    follow_redirect!
    assert_includes response.body, "Unlock to edit"

    # Wrong secret via magic link redirects cleanly without unlocking
    get map_path(map.slug, secret: "wrong-secret")
    assert_redirected_to map_path(map.slug)
    follow_redirect!
    assert_includes response.body, "Unlock to edit"

    # Unknown slug redirects cleanly to landing page with alert
    get "/definitely-does-not-exist-999"
    assert_redirected_to root_path
    follow_redirect!
    assert_includes response.body, "No map found"
  end

  test "auto-generates unique slugs from title and preserves photos on invalid marker update" do
    post maps_path, params: { map: { title: "Fish & Chips <SF>", edit_secret: "" } }
    map = Map.order(:id).last
    assert_equal "fish-chips-sf", map.slug
    assert_redirected_to map_path(map.slug)

    # Second map with identical title auto-generates a unique slug
    post maps_path, params: { map: { title: "Fish & Chips <SF>", edit_secret: "" } }
    map2 = Map.order(:id).last
    assert_not_equal map.slug, map2.slug
    assert map2.slug.start_with?("fish-chips-sf-")

    # Attach photo, then submit invalid update (blank title) with remove_photo_ids -> photo must NOT be purged
    marker = map.markers.create!(title: "Pier Spot", latitude: 37.8, longitude: -122.4)
    marker.photos.attach(io: StringIO.new(minimal_png), filename: "keep.png", content_type: "image/png")
    photo_id = marker.photos.attachments.first.id

    patch map_marker_path(map.slug, marker),
      params: { marker: { title: "" }, remove_photo_ids: [ photo_id ] },
      as: :turbo_stream
    assert_response :unprocessable_entity
    assert_equal 1, marker.reload.photos.count

    # Preview title badge escapes Pango XML special characters without error
    renderer = MapPreviewRenderer.new(map)
    blank_canvas = (Vips::Image.black(1200, 630, bands: 3) + [ 229, 233, 236 ]).cast(:uchar).copy(interpretation: :srgb)
    badged = renderer.send(:draw_title_badge, blank_canvas)
    assert_equal 1200, badged.width
    assert_equal 630, badged.height
  end

  private

  def minimal_png
    chunk = ->(type, data) { t = type.b; d = data.b; [ d.bytesize ].pack("N") + t + d + [ Zlib.crc32(t + d) ].pack("N") }
    ihdr = [ 2, 2, 8, 2, 0, 0, 0 ].pack("N2C5")
    raw = ("\x00".b + "\x00\x88\xff".b * 2) * 2
    "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", ihdr) + chunk.call("IDAT", Zlib::Deflate.deflate(raw)) + chunk.call("IEND", "")
  end
end
