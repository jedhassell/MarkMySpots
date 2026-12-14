require "net/http"
require "uri"
require "erb"
require "fileutils"
require "vips"

class MapPreviewRenderer
  WIDTH = 1200
  HEIGHT = 630
  TILE_SIZE = 256
  MAX_PREVIEW_PINS = 150

  BASEMAP_CONFIGS = {
    "voyager" => {
      urls: [ "https://server.arcgisonline.com/ArcGIS/rest/services/World_Topo_Map/MapServer/tile/%<z>d/%<y>d/%<x>d" ],
      max_zoom: 17,
      dark_badge: false
    },
    "osm" => {
      urls: [ "https://server.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/%<z>d/%<y>d/%<x>d" ],
      max_zoom: 17,
      dark_badge: false
    },
    "light" => {
      urls: [
        "https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Light_Gray_Base/MapServer/tile/%<z>d/%<y>d/%<x>d",
        "https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Light_Gray_Reference/MapServer/tile/%<z>d/%<y>d/%<x>d"
      ],
      max_zoom: 15,
      dark_badge: false
    },
    "dark" => {
      urls: [
        "https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Dark_Gray_Base/MapServer/tile/%<z>d/%<y>d/%<x>d",
        "https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Dark_Gray_Reference/MapServer/tile/%<z>d/%<y>d/%<x>d"
      ],
      max_zoom: 15,
      dark_badge: true
    },
    "satellite" => {
      urls: [
        "https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/%<z>d/%<y>d/%<x>d",
        "https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Boundaries_and_Places/MapServer/tile/%<z>d/%<y>d/%<x>d"
      ],
      max_zoom: 17,
      dark_badge: true
    }
  }.freeze

  def self.render_or_cached(map)
    new(map).render_or_cached
  end

  def initialize(map)
    @map = map
    @markers = map.markers.to_a
    @config = BASEMAP_CONFIGS[map.basemap] || BASEMAP_CONFIGS["voyager"]
  end

  def render_or_cached
    cache_dir = Rails.root.join("storage", "previews")
    FileUtils.mkdir_p(cache_dir)

    key = @map.preview_cache_key
    cache_path = cache_dir.join("#{@map.slug}-#{key}.jpg")
    return File.binread(cache_path) if cache_path.exist?

    bytes = render_jpeg
    Dir.glob(cache_dir.join("#{@map.slug}-*.jpg")).each do |old_file|
      File.delete(old_file) if old_file != cache_path.to_s
    rescue StandardError
      nil
    end
    File.binwrite(cache_path, bytes)
    bytes
  rescue StandardError => e
    Rails.logger.warn("MapPreviewRenderer failed for '#{@map.slug}': #{e.class}: #{e.message}")
    fallback_bytes
  end

  def render_jpeg
    zoom, center_x, center_y = compute_viewport
    top_left_x = center_x - (WIDTH / 2.0)
    top_left_y = center_y - (HEIGHT / 2.0)

    canvas = build_tile_canvas(zoom, top_left_x, top_left_y)
    canvas = draw_markers(canvas, zoom, top_left_x, top_left_y)
    canvas = draw_title_badge(canvas)
    canvas = canvas.extract_band(0, n: 3) if canvas.bands > 3
    canvas.write_to_buffer(".jpg[Q=86,interlace=true,strip=true]")
  end

  private

  def compute_viewport
    max_z = @config[:max_zoom]

    if @markers.empty?
      z = [ 12, max_z ].min
      return [ z, world_x(-122.4194, z), world_y(37.7749, z) ]
    end

    if @markers.size == 1
      m = @markers.first
      z = [ 14, max_z ].min
      return [ z, world_x(m.longitude.to_f, z), world_y(m.latitude.to_f, z) ]
    end

    lats = @markers.map { |m| m.latitude.to_f }
    lngs = @markers.map { |m| m.longitude.to_f }
    min_lat, max_lat = lats.minmax
    min_lng, max_lng = lngs.minmax

    chosen_zoom = 2
    max_z.downto(2) do |z|
      span_x = (world_x(max_lng, z) - world_x(min_lng, z)).abs
      span_y = (world_y(min_lat, z) - world_y(max_lat, z)).abs
      if span_x <= (WIDTH - 240) && span_y <= (HEIGHT - 220)
        chosen_zoom = z
        break
      end
    end

    cx = (world_x(min_lng, chosen_zoom) + world_x(max_lng, chosen_zoom)) / 2.0
    cy = (world_y(min_lat, chosen_zoom) + world_y(max_lat, chosen_zoom)) / 2.0
    [ chosen_zoom, cx, cy + 20.0 ]
  end

  def build_tile_canvas(zoom, top_left_x, top_left_y)
    min_tx = (top_left_x / TILE_SIZE).floor
    max_tx = ((top_left_x + WIDTH) / TILE_SIZE).floor
    min_ty = (top_left_y / TILE_SIZE).floor
    max_ty = ((top_left_y + HEIGHT) / TILE_SIZE).floor
    max_tile_index = (1 << zoom) - 1

    coords = []
    (min_ty..max_ty).each do |ty|
      next if ty < 0 || ty > max_tile_index
      (min_tx..max_tx).each do |tx|
        coords << [ tx, ty, tx % (1 << zoom) ]
      end
    end

    fetched = {}
    mutex = Mutex.new
    threads = coords.map do |tx, ty, wrapped_tx|
      Thread.new do
        tile = fetch_composite_tile(zoom, wrapped_tx, ty)
        mutex.synchronize { fetched[[ tx, ty ]] = tile } if tile
      end
    end
    threads.each(&:join)

    raise "No map tiles could be fetched" if fetched.empty?

    grid_w = (max_tx - min_tx + 1) * TILE_SIZE
    grid_h = (max_ty - min_ty + 1) * TILE_SIZE
    bg_rgb = @config[:dark_badge] ? [ 34, 38, 46 ] : [ 229, 233, 236 ]
    grid = (Vips::Image.black(grid_w, grid_h, bands: 3) + bg_rgb).cast(:uchar).copy(interpretation: :srgb)

    coords.each do |tx, ty, _|
      tile = fetched[[ tx, ty ]]
      next unless tile

      ox = (tx - min_tx) * TILE_SIZE
      oy = (ty - min_ty) * TILE_SIZE
      grid = grid.insert(tile, ox, oy)
    end

    crop_x = (top_left_x - (min_tx * TILE_SIZE)).round.clamp(0, [ grid_w - WIDTH, 0 ].max)
    crop_y = (top_left_y - (min_ty * TILE_SIZE)).round.clamp(0, [ grid_h - HEIGHT, 0 ].max)
    grid.crop(crop_x, crop_y, WIDTH, HEIGHT)
  end

  def fetch_composite_tile(zoom, x, y)
    base_bytes = http_get(format(@config[:urls].first, z: zoom, x: x, y: y))
    return nil if base_bytes.blank?

    tile = Vips::Image.new_from_buffer(base_bytes, "")
    tile = tile.extract_band(0, n: 3) if tile.bands > 3
    tile = tile.bandjoin([ tile, tile ]) if tile.bands == 1

    @config[:urls].drop(1).each do |overlay_template|
      ov_bytes = http_get(format(overlay_template, z: zoom, x: x, y: y))
      next if ov_bytes.blank?

      ov = Vips::Image.new_from_buffer(ov_bytes, "")
      tile = tile.composite(ov, :over).extract_band(0, n: 3)
    rescue StandardError
      next
    end

    tile.cast(:uchar)
  rescue StandardError
    nil
  end

  def http_get(url)
    uri = URI(url)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = 3
    http.read_timeout = 4
    req = Net::HTTP::Get.new(uri.request_uri)
    req["User-Agent"] = "MarkMySpots/2.0 (https://markmyspots.dpdns.org)"
    res = http.request(req)
    res.is_a?(Net::HTTPSuccess) ? res.body : nil
  rescue StandardError
    nil
  end

  def draw_markers(canvas, zoom, top_left_x, top_left_y)
    pins = @markers.map do |m|
      {
        x: (world_x(m.longitude.to_f, zoom) - top_left_x).round,
        y: (world_y(m.latitude.to_f, zoom) - top_left_y).round,
        rgb: hex_to_rgb(m.color_meta[:hex])
      }
    end.select { |p| p[:x].between?(10, WIDTH - 10) && p[:y].between?(10, HEIGHT - 10) }
       .first(MAX_PREVIEW_PINS)
       .sort_by { |p| p[:y] }

    return canvas if pins.empty?

    # Cache supersampled 2x RGBA pin stamps per color for fast rendering on large maps
    pin_stamps = {}
    out = canvas
    pins.each do |pin|
      stamp = (pin_stamps[pin[:rgb]] ||= build_pin_stamp(pin[:rgb]))
      # Anchor pin bottom-center at (pin[:x], pin[:y])
      left = pin[:x] - (stamp.width / 2)
      top = pin[:y] - stamp.height + 6
      out = composite_at(out, stamp, left, top)
    end
    out
  end

  def build_pin_stamp(rgb)
    # Render at 2x resolution then downsample for smooth antialiased edges
    w = 96
    h = 124
    cx = 48
    cy = 44

    # Soft ground shadow
    shadow_alpha = Vips::Image.black(w, h).draw_circle(110, cx, 108, 22, fill: true).gaussblur(5.0)
    shadow = solid_rgba(w, h, [ 15, 23, 42 ], shadow_alpha)

    # White outer border (teardrop = circle + tapered stem)
    outer = Vips::Image.black(w, h)
    outer = outer.draw_circle(255, cx, cy, 36, fill: true)
    (0..54).each do |dy|
      r = [ (34.0 * (1.0 - (dy / 56.0) ** 0.85)).round, 2 ].max
      outer = outer.draw_circle(255, cx, cy + 12 + dy, r, fill: true)
    end
    white_pin = solid_rgba(w, h, [ 255, 255, 255 ], outer)

    # Colored inner teardrop
    inner = Vips::Image.black(w, h)
    inner = inner.draw_circle(255, cx, cy, 29, fill: true)
    (0..45).each do |dy|
      r = [ (27.0 * (1.0 - (dy / 47.0) ** 0.85)).round, 1 ].max
      inner = inner.draw_circle(255, cx, cy + 12 + dy, r, fill: true)
    end
    colored_pin = solid_rgba(w, h, rgb, inner)

    # Crisp white center dot
    dot_alpha = Vips::Image.black(w, h).draw_circle(255, cx, cy, 11, fill: true)
    dot = solid_rgba(w, h, [ 255, 255, 255 ], dot_alpha)

    pin = shadow.composite(white_pin, :over).composite(colored_pin, :over).composite(dot, :over)
    pin.resize(0.5, kernel: :lanczos3)
  end

  def draw_title_badge(canvas)
    title_str = ERB::Util.html_escape(@map.title.to_s.truncate(38))
    spots_label = @markers.size == 1 ? "1 spot" : "#{@markers.size} spots"
    sub_str = ERB::Util.html_escape("#{spots_label}  ·  Mark My Spots")

    title_mask = Vips::Image.text(title_str, font: "Sans Bold 21", dpi: 96)
    sub_mask = Vips::Image.text(sub_str, font: "Sans 12", dpi: 96)

    text_w = [ title_mask.width, sub_mask.width ].max
    card_w = [ [ text_w + 88, 300 ].max, WIDTH - 72 ].min
    card_h = 84

    bg_rgb = @config[:dark_badge] ? [ 15, 20, 28 ] : [ 252, 251, 247 ]
    border_rgb = @config[:dark_badge] ? [ 56, 66, 84 ] : [ 207, 198, 180 ]
    title_rgb = @config[:dark_badge] ? [ 248, 250, 252 ] : [ 21, 26, 30 ]
    sub_rgb = @config[:dark_badge] ? [ 148, 163, 184 ] : [ 94, 87, 74 ]

    card = solid_rgba(card_w, card_h, bg_rgb, 240)
    # 2px border
    card = card.draw_rect(border_rgb + [ 255 ], 0, 0, card_w, 2, fill: true)
    card = card.draw_rect(border_rgb + [ 255 ], 0, card_h - 2, card_w, 2, fill: true)
    card = card.draw_rect(border_rgb + [ 255 ], 0, 0, 2, card_h, fill: true)
    card = card.draw_rect(border_rgb + [ 255 ], card_w - 2, 0, 2, card_h, fill: true)

    # Vermilion accent bar on the left edge of the card
    card = card.draw_rect([ 194, 65, 45, 255 ], 0, 0, 6, card_h, fill: true)

    # Small vermilion pin dot
    card = card.draw_circle([ 194, 65, 45, 255 ], 34, 42, 11, fill: true)
    card = card.draw_circle([ 255, 255, 255, 255 ], 34, 42, 4, fill: true)

    # Composite title and subtitle text onto card
    title_img = solid_rgba(title_mask.width, title_mask.height, title_rgb, title_mask)
    sub_img = solid_rgba(sub_mask.width, sub_mask.height, sub_rgb, sub_mask)

    card = composite_at(card, title_img, 60, 18)
    card = composite_at(card, sub_img, 60, 50)

    # Subtle drop shadow behind card
    shadow = solid_rgba(card_w, card_h, [ 15, 23, 42 ], 65)
    out = composite_at(canvas, shadow, 40, HEIGHT - card_h - 28)
    composite_at(out, card, 34, HEIGHT - card_h - 34)
  end

  def solid_rgba(width, height, rgb, alpha)
    rgb_img = (Vips::Image.black(width, height, bands: 3) + rgb).cast(:uchar).copy(interpretation: :srgb)
    alpha_img = if alpha.is_a?(Vips::Image)
      alpha.cast(:uchar)
    else
      (Vips::Image.black(width, height) + alpha).cast(:uchar)
    end
    rgb_img.bandjoin(alpha_img).copy(interpretation: :srgb)
  end

  def composite_at(base, overlay, x, y)
    # Clip overlay safely to base image bounds
    bx = [ x, 0 ].max
    by = [ y, 0 ].max
    ox = bx - x
    oy = by - y
    cw = [ overlay.width - ox, base.width - bx ].min
    ch = [ overlay.height - oy, base.height - by ].min
    return base if cw <= 0 || ch <= 0

    cropped_ov = overlay.crop(ox, oy, cw, ch)
    base_rgba = base.bands == 3 ? base.bandjoin(255) : base
    region = base_rgba.crop(bx, by, cw, ch)
    blended = region.composite(cropped_ov, :over)
    blended = blended.extract_band(0, n: base.bands) if blended.bands != base.bands
    base.insert(blended, bx, by)
  end

  def hex_to_rgb(hex)
    clean = hex.to_s.delete("#")
    [ clean[0..1].to_i(16), clean[2..3].to_i(16), clean[4..5].to_i(16) ]
  end

  def world_x(lng, zoom)
    ((lng + 180.0) / 360.0) * (TILE_SIZE * (1 << zoom))
  end

  def world_y(lat, zoom)
    clamped = lat.clamp(-85.05112878, 85.05112878)
    rad = clamped * Math::PI / 180.0
    ((1.0 - Math.log(Math.tan(rad) + (1.0 / Math.cos(rad))) / Math::PI) / 2.0) * (TILE_SIZE * (1 << zoom))
  end

  def fallback_bytes
    File.binread(Rails.root.join("public", "og-preview-sf.jpg"))
  end
end
