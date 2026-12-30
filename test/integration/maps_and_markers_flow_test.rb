require "test_helper"
require "bcrypt"
require "zlib"

class MapsAndMarkersFlowTest < ActionDispatch::IntegrationTest
  include ActionMailer::TestHelper
  include ActiveJob::TestHelper
  test "full zero-login map creation, secret lock/unlock, magic link, rich text & photo marker workflow" do
    # 1. Landing page renders cleanly
    get root_path
    assert_response :success
    assert_select "h1", /no account required/i
    assert_select 'input[type="password"][name="map[edit_secret]"]'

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
    assert_select 'input[type="password"][name="map[edit_secret]"]'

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

    # 5. Lock session -> read-only mode blocks edits and hides search bar
    delete lock_map_path(map.slug)
    assert_redirected_to map_path(map.slug)
    follow_redirect!
    assert_includes response.body, "Unlock to edit"
    assert_select 'input[type="password"][name="edit_secret"]'
    assert_select 'input[type="password"][data-clipboard-target="magicSecret"]'
    assert_not_includes response.body, "Search places to add..."
    assert_includes response.headers["Cache-Control"].to_s, "no-store"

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
    assert_includes response.body, "Search places to add..."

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

  test "metrics dashboard requires hashed password, shows map & marker analytics, and bypasses Cloudflare cache" do
    prev_hash = ENV["METRICS_PASSWORD_HASH"]
    ENV["METRICS_PASSWORD_HASH"] = BCrypt::Password.create("test-metrics-pass")

    map = Map.create!(title: "Metrics Test Map", slug: "metrics-test-map")
    map.markers.create!(title: "Coffee Stop", latitude: 37.77, longitude: -122.41)
    get map_path(map.slug)
    assert_response :success
    get map_path(map.slug)
    assert_response :success

    newer_map = Map.create!(title: "Metrics Newer Zero-View Map", slug: "metrics-newer-map")

    # Unauthenticated request shows login gate and no-store header
    get metrics_path
    assert_response :success
    assert_includes response.body, "Unlock Metrics"
    assert_not_includes response.body, "Metrics Test Map"
    assert_includes response.headers["Cache-Control"].to_s, "no-store"

    # Unauthenticated sitemap toggle is forbidden and leaves in_sitemap unchanged
    patch metrics_toggle_sitemap_path(map), as: :turbo_stream
    assert_response :forbidden
    assert_not map.reload.in_sitemap?

    # Wrong password rejected
    post metrics_login_path, params: { password: "wrong-password" }
    assert_redirected_to metrics_path
    follow_redirect!
    assert_includes response.body, "Invalid metrics password"
    assert_not_includes response.body, "Metrics Test Map"

    # Correct password unlocks dashboard (default sort: most viewed first)
    post metrics_login_path, params: { password: "test-metrics-pass" }
    assert_redirected_to metrics_path
    follow_redirect!
    assert_response :success
    assert_includes response.body, "Metrics Test Map"
    assert_includes response.body, "Coffee Stop"
    assert_includes response.body, "Total Views"
    assert_includes response.body, "Sitemap"
    assert_includes response.body, "Newest Maps"
    assert_includes response.body, "Newest Markers"
    assert_not_includes response.body, ">Home<"
    assert_includes response.body, 'href="#all-maps"'
    assert_includes response.body, 'href="#last-14-days"'
    assert_includes response.body, 'href="#newest-maps"'
    assert_includes response.body, 'href="#newest-markers"'
    assert_includes response.body, 'id="all-maps"'
    assert_includes response.body, 'id="last-14-days"'
    assert_includes response.body, 'id="newest-maps"'
    assert_includes response.body, 'id="newest-markers"'
    assert response.body.index(map.title) < response.body.index(newer_map.title), "Expected higher-view map first in default views sort"

    # Sort toggle: most recent puts newer map before higher-view older map
    get metrics_path(sort: "recent")
    assert_response :success
    assert_includes response.body, "1d views"
    assert_includes response.body, "1d Views"
    assert_includes response.body, "7d views"
    assert response.body.index(newer_map.title) < response.body.index(map.title), "Expected newer map first when sort=recent"

    # Sort toggle: 1d views and 7d views sort independently by their respective windows
    map.update_column(:views_count, 10)
    4.times { map.map_views.create!(created_at: 3.days.ago) }
    3.times { newer_map.map_views.create!(created_at: 2.hours.ago) }

    get metrics_path(sort: "views_1d")
    assert_response :success
    assert response.body.index(newer_map.title) < response.body.index(map.title), "Expected higher 1d-view map first when sort=views_1d"

    get metrics_path(sort: "views_7d")
    assert_response :success
    assert response.body.index(map.title) < response.body.index(newer_map.title), "Expected higher 7d-view map first when sort=views_7d"

    get metrics_path(sort: "views")
    assert_response :success
    assert response.body.index(map.title) < response.body.index(newer_map.title), "Expected higher all-time-view map first when sort=views"

    # Toggle sitemap on/off via Turbo Stream
    assert_not map.reload.in_sitemap?
    patch metrics_toggle_sitemap_path(map, sort: "views"), as: :turbo_stream
    assert_response :success
    assert map.reload.in_sitemap?
    assert_includes response.body, "On"

    patch metrics_toggle_sitemap_path(map, sort: "views"), as: :turbo_stream
    assert_response :success
    assert_not map.reload.in_sitemap?
    assert_includes response.body, "Off"

    # Sign out locks dashboard again
    delete metrics_logout_path
    assert_redirected_to metrics_path
    follow_redirect!
    assert_includes response.body, "Unlock Metrics"
  ensure
    if prev_hash.nil?
      ENV.delete("METRICS_PASSWORD_HASH")
    else
      ENV["METRICS_PASSWORD_HASH"] = prev_hash
    end
  end

  test "serves SEO sitemap with populated maps, canonical tags, JSON-LD, and noindex on metrics" do
    ex_map = Map.create!(title: "San Francisco Weekend Guide", slug: "example", in_sitemap: true)
    ex_map.markers.create!(title: "Dolores Park", latitude: 37.7596, longitude: -122.4269)

    user_map = Map.create!(title: "Best Tacos in SF", slug: "best-tacos-sf", in_sitemap: true)
    user_marker = user_map.markers.create!(
      title: "La Taqueria",
      address: "2889 Mission St, San Francisco, CA",
      latitude: 37.7509,
      longitude: -122.4181,
      content: "<div>Order the carne asada super burrito dorado style.</div>"
    )

    unlisted_map = Map.create!(title: "Private Draft Map", slug: "private-draft-map")
    unlisted_map.markers.create!(title: "Hidden Gem", latitude: 37.77, longitude: -122.41)

    empty_map = Map.create!(title: "Empty Test Map", slug: "empty-test-map", in_sitemap: true)

    # Sitemap exposes root, /example, and populated in_sitemap maps (skipping unlisted and empty maps)
    get sitemap_path(format: :xml)
    assert_response :success
    assert_includes response.media_type, "xml"
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    assert_includes response.body, "http://www.example.com/"
    assert_includes response.body, "http://www.example.com/example"
    assert_includes response.body, "http://www.example.com/#{user_map.slug}"
    assert_not_includes response.body, unlisted_map.slug
    assert_not_includes response.body, empty_map.slug

    # Landing page has canonical tag, JSON-LD WebApplication schema, and no noindex
    get root_path(utm_source: "test")
    assert_response :success
    assert_includes response.body, '<link rel="canonical" href="http://www.example.com/">'
    assert_includes response.body, "application/ld+json"
    assert_includes response.body, "WebApplication"
    assert_not_includes response.body, "noindex"

    # /example stays indexable with clean canonical URL
    get map_path("example", secret: "ignored-query")
    assert_response :redirect # ?secret strips query and redirects
    get map_path("example")
    assert_response :success
    assert_includes response.body, '<link rel="canonical" href="http://www.example.com/example">'
    assert_not_includes response.body, "noindex"

    # Opted-in user maps are indexable with canonical URL, spot names in meta description, and JSON-LD ItemList
    get map_path(user_map.slug)
    assert_response :success
    assert_includes response.body, %(<link rel="canonical" href="http://www.example.com/#{user_map.slug}">)
    assert_includes response.body, "La Taqueria"
    assert_not_includes response.body, "noindex"

    ld_match = response.body.match(%r{<script type="application/ld\+json">(.*?)</script>}m)
    assert ld_match, "Expected JSON-LD script block on indexed map"
    ld_data = JSON.parse(ld_match[1])
    assert_equal "ItemList", ld_data["@type"]
    assert_equal 1, ld_data["numberOfItems"]
    place = ld_data["itemListElement"].first["item"]
    assert_equal "La Taqueria", place["name"]
    assert_equal "2889 Mission St, San Francisco, CA", place["address"]
    assert_includes place["description"], "carne asada super burrito dorado style"
    assert_equal map_url(user_map.slug, spot: user_marker.id), place["url"]
    assert_equal 37.7509, place.dig("geo", "latitude")
    assert_equal(-122.4181, place.dig("geo", "longitude"))

    # Maps not in sitemap include noindex, nofollow and omit JSON-LD
    get map_path(unlisted_map.slug)
    assert_response :success
    assert_includes response.body, '<meta name="robots" content="noindex, nofollow">'
    assert_not_includes response.body, "application/ld+json"

    # /metrics remains blocked from search engines
    get metrics_path
    assert_response :success
    assert_includes response.body, '<meta name="robots" content="noindex, nofollow">'
  end

  test "open maps cannot have a map key added after creation" do
    map = Map.create!(title: "Open Trail Guide", slug: "open-trail-guide")
    assert map.open_for_editing?

    get map_path(map.slug)
    assert_response :success
    assert_not_includes response.body, "Add a map key"

    patch map_path(map.slug), params: {
      map: { title: "Open Trail Guide Updated", edit_secret: "hijack-key" }
    }
    assert_redirected_to map_path(map.slug)

    map.reload
    assert_equal "Open Trail Guide Updated", map.title
    assert map.open_for_editing?
    assert_not map.secret_protected?
  end

  test "map creation emails link and supports signed Manage Map Key link" do
    # Homepage renders Email inside key section with Optional in placeholder, not label
    get root_path
    assert_response :success
    assert_select 'label[for="map_creator_email"]', text: "Email"
    assert_select 'input#map_creator_email[placeholder*="Optional"]'
    assert_includes response.body, "Used only for changing key settings later."

    # Blank email sends no mail
    assert_no_enqueued_jobs(only: ActionMailer::MailDeliveryJob) do
      post maps_path, params: { map: { title: "No Email Map", slug: "no-email-map", edit_secret: "", creator_email: "" } }
    end
    assert_redirected_to map_path("no-email-map")

    # Invalid email fails validation
    post maps_path, params: { map: { title: "Bad Email Map", slug: "bad-email-map", creator_email: "not-an-email" } }
    assert_response :unprocessable_entity
    assert_includes response.body, "valid email"

    # Open map with email delivers Warm Atlas email containing Manage Map Key link
    assert_emails 1 do
      perform_enqueued_jobs do
        post maps_path, params: {
          map: { title: "Email Open Map", slug: "email-open-map", edit_secret: "", creator_email: "creator@example.com" }
        }
      end
    end
    assert_redirected_to map_path("email-open-map")
    open_map = Map.find_by!(slug: "email-open-map")
    mail = ActionMailer::Base.deliveries.last
    assert_equal [ "creator@example.com" ], mail.to
    token_match = mail.text_part.body.to_s.match(%r{/email-open-map/manage-key\?token=([^\s]+)})
    assert token_match, "Expected signed manage-key token URL in email"
    token = CGI.unescape(token_match[1])

    # Forged token is rejected
    get manage_map_key_path(open_map.slug, token: "forged-token")
    assert_redirected_to map_path(open_map.slug)
    post manage_map_key_path(open_map.slug), params: { token: "forged-token", edit_secret: "hijack" }
    assert_redirected_to map_path(open_map.slug)
    assert open_map.reload.open_for_editing?

    # Valid token renders Manage Map Key page with noindex and homepage wording
    get manage_map_key_path(open_map.slug, token: token)
    assert_response :success
    assert_includes response.body, '<meta name="robots" content="noindex, nofollow">'
    assert_includes response.body, "Manage Map Key"
    assert_includes response.body, "Leave blank to allow anyone to edit."
    assert_select 'input[type="password"][name="edit_secret"]'

    # Submitting valid token with a key sets it and unlocks the session
    post manage_map_key_path(open_map.slug), params: { token: token, edit_secret: "my-new-key-2026" }
    assert_redirected_to map_path(open_map.slug)
    assert open_map.reload.secret_protected?
    assert open_map.authenticate_edit_secret("my-new-key-2026")
    follow_redirect!
    assert_includes response.body, "Add Spot"

    # Same link can rotate the key
    post manage_map_key_path(open_map.slug), params: { token: token, edit_secret: "rotated-key-2027" }
    assert_redirected_to map_path(open_map.slug)
    assert open_map.reload.authenticate_edit_secret("rotated-key-2027")
    assert_not open_map.authenticate_edit_secret("my-new-key-2026")

    # Leaving key blank clears it and opens editing to everyone
    post manage_map_key_path(open_map.slug), params: { token: token, edit_secret: "" }
    assert_redirected_to map_path(open_map.slug)
    assert open_map.reload.open_for_editing?

    # Protected map with email omits the edit key value and includes Manage Map Key link
    assert_emails 1 do
      perform_enqueued_jobs do
        post maps_path, params: {
          map: { title: "Email Locked Map", slug: "email-locked-map", edit_secret: "keep-me-private", creator_email: "owner@example.com" }
        }
      end
    end
    locked_mail = ActionMailer::Base.deliveries.last
    assert_includes locked_mail.text_part.body.to_s, "http://www.example.com/email-locked-map"
    assert_includes locked_mail.text_part.body.to_s, "/email-locked-map/manage-key?token="
    assert_not_includes locked_mail.text_part.body.to_s, "keep-me-private"
    assert_not_includes locked_mail.html_part.body.to_s, "keep-me-private"
  end

  test "marker detail omits placeholder and collapses spacing when notes are blank" do
    map = Map.create!(title: "Compact Detail Map", slug: "compact-detail-map")

    bare_marker = map.markers.create!(title: "Plain Spot", latitude: 37.76, longitude: -122.42)
    get map_marker_path(map.slug, bare_marker)
    assert_response :success
    assert_not_includes response.body, "No notes yet."
    assert_select 'a[aria-label="Open in Google Maps"][href=?]', bare_marker.google_maps_url, text: ""
    assert_select 'a[aria-label="Edit spot"]', text: ""
    assert_select 'button[aria-label="Delete spot"]', text: ""
    assert_not_includes response.body, "overflow-y-auto px-5 py-4 space-y-5"

    photo_marker = map.markers.create!(title: "Photo Only Spot", latitude: 37.77, longitude: -122.43)
    photo_marker.photos.attach(io: StringIO.new(minimal_png), filename: "spot.png", content_type: "image/png")
    get map_marker_path(map.slug, photo_marker)
    assert_response :success
    assert_not_includes response.body, "No notes yet."
    assert_select 'a[aria-label="Open in Google Maps"][href=?]', photo_marker.google_maps_url, text: ""
    assert_includes response.body, "spot.png"
    assert_includes response.body, "overflow-y-auto px-5 py-4 space-y-5"

    noted_marker = map.markers.create!(
      title: "Noted Spot",
      latitude: 37.78,
      longitude: -122.44,
      content: "<div>Great coffee here.</div>"
    )
    get map_marker_path(map.slug, noted_marker)
    assert_response :success
    assert_select 'a[aria-label="Open in Google Maps"][href=?]', noted_marker.google_maps_url, text: ""
    assert_includes response.body, "Great coffee here."
    assert_includes response.body, "overflow-y-auto px-5 py-4 space-y-5"
  end

  test "renders locate me button and preserves spot deep link query param" do
    map = Map.create!(title: "Deep Link Map", slug: "deep-link-map", edit_secret: "map-key-123")
    marker = map.markers.create!(title: "Target Spot", latitude: 37.76, longitude: -122.42)

    get map_path(map.slug, spot: marker.id)
    assert_response :success
    assert_select 'button[data-action="map#locateMe"][aria-label="Locate me"]'
    assert_includes response.body, %(<link rel="canonical" href="http://www.example.com/#{map.slug}">)

    get map_path(map.slug, secret: "map-key-123", spot: marker.id)
    assert_redirected_to map_path(map.slug, spot: marker.id)
  end

  test "marker form exposes all 8 pin colors and icons and updates them" do
    map = Map.create!(title: "Icon Picker Map", slug: "icon-picker-map")

    get new_map_marker_path(map.slug, latitude: 37.76, longitude: -122.42)
    assert_response :success
    Marker::COLORS.each_key do |color|
      assert_select 'input[type="radio"][name="marker[color]"][value=?]', color
    end
    Marker::ICONS.each_key do |icon|
      assert_select 'input[type="radio"][name="marker[icon]"][value=?]', icon
    end

    marker = map.markers.create!(
      title: "Roastery",
      latitude: 37.76,
      longitude: -122.42,
      color: "violet",
      icon: "coffee"
    )

    get edit_map_marker_path(map.slug, marker)
    assert_response :success
    assert_select 'input[type="radio"][name="marker[color]"][value="violet"][checked]'
    assert_select 'input[type="radio"][name="marker[icon]"][value="coffee"][checked]'

    patch map_marker_path(map.slug, marker),
      params: { marker: { color: "teal", icon: "utensils" } },
      as: :turbo_stream
    assert_response :success
    assert_equal "teal", marker.reload.color
    assert_equal "utensils", marker.reload.icon
    assert_includes response.body, "utensils"
    assert_includes response.body, "teal"
  end

  test "metrics newest markers shows the latest 100 markers" do
    prev_hash = ENV["METRICS_PASSWORD_HASH"]
    ENV["METRICS_PASSWORD_HASH"] = BCrypt::Password.create("test-metrics-pass")

    map = Map.create!(title: "Many Markers Map", slug: "many-markers-map")
    base_time = 2.hours.ago
    rows = (1..105).map do |i|
      ts = base_time + i.seconds
      {
        map_id: map.id,
        title: format("Bulk Spot %03d", i),
        latitude: 37.76,
        longitude: -122.42,
        color: "coral",
        icon: "pin",
        created_at: ts,
        updated_at: ts
      }
    end
    Marker.insert_all!(rows)

    post metrics_login_path, params: { password: "test-metrics-pass" }
    follow_redirect!
    assert_response :success
    assert_includes response.body, "Bulk Spot 105"
    assert_includes response.body, "Bulk Spot 006"
    assert_not_includes response.body, "Bulk Spot 005"
  ensure
    if prev_hash.nil?
      ENV.delete("METRICS_PASSWORD_HASH")
    else
      ENV["METRICS_PASSWORD_HASH"] = prev_hash
    end
  end

  private

  def minimal_png
    chunk = ->(type, data) { t = type.b; d = data.b; [ d.bytesize ].pack("N") + t + d + [ Zlib.crc32(t + d) ].pack("N") }
    ihdr = [ 2, 2, 8, 2, 0, 0, 0 ].pack("N2C5")
    raw = ("\x00".b + "\x00\x88\xff".b * 2) * 2
    "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", ihdr) + chunk.call("IDAT", Zlib::Deflate.deflate(raw)) + chunk.call("IEND", "")
  end
end
