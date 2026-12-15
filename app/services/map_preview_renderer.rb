require "net/http"
require "uri"
require "erb"
require "fileutils"
require "json"
require "rbconfig"
require "vips"

class MapPreviewRenderer
  WIDTH = 1200
  HEIGHT = 630
  TILE_SIZE = 256
  MAX_PREVIEW_PINS = 150
  MAX_TILE_FETCH_THREADS = 4
  SUBPROCESS_TIMEOUT_SECONDS = 15
  RENDER_MUTEX = Mutex.new

  if Vips.respond_to?(:concurrency_set)
    begin
      Vips.concurrency_set(1)
    rescue StandardError
      nil
    end
  end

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

  def self.from_payload(payload)
    new(
      nil,
      title: payload["title"] || payload[:title],
      basemap: payload["basemap"] || payload[:basemap],
      markers: payload["markers"] || payload[:markers] || []
    )
  end

  def initialize(map = nil, title: nil, basemap: nil, markers: nil)
    @map = map
    @title = (map ? map.title : title).to_s
    @basemap = (map ? map.basemap : basemap).to_s
    @marker_points = if map
      map.markers.map do |m|
        { lat: m.latitude.to_f, lng: m.longitude.to_f, hex: m.color_meta[:hex] }
      end
    else
      Array(markers).map do |m|
        {
          lat: (m["lat"] || m[:lat]).to_f,
          lng: (m["lng"] || m[:lng]).to_f,
          hex: (m["hex"] || m[:hex] || "#C2412D").to_s
        }
      end
    end
    @config = BASEMAP_CONFIGS[@basemap] || BASEMAP_CONFIGS["voyager"]
  end

  def render_or_cached
    cache_dir = Rails.root.join("storage", "previews")
    FileUtils.mkdir_p(cache_dir)

    key = @map.preview_cache_key
    cache_path = cache_dir.join("#{@map.slug}-#{key}.jpg")
    return File.binread(cache_path) if cache_path.exist?

    RENDER_MUTEX.synchronize do
      return File.binread(cache_path) if cache_path.exist?

      tmp_path = cache_dir.join(".tmp-#{Process.pid}-#{Thread.current.object_id}-#{key}.jpg")
      begin
        render_via_subprocess(tmp_path)
        File.rename(tmp_path, cache_path)
      ensure
        File.delete(tmp_path) if tmp_path.exist?
      end

      Dir.glob(cache_dir.join("#{@map.slug}-*.jpg")).each do |old_file|
        File.delete(old_file) if old_file != cache_path.to_s
      rescue StandardError
        nil
      end
      File.binread(cache_path)
    end
  rescue StandardError => e
    Rails.logger.warn("MapPreviewRenderer failed for '#{@map&.slug}': #{e.class}: #{e.message}")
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

    if @marker_points.empty?
      z = [ 12, max_z ].min
      return [ z, world_x(-122.4194, z), world_y(37.7749, z) ]
    end

    if @marker_points.size == 1
      m = @marker_points.first
      z = [ 14, max_z ].min
      return [ z, world_x(m[:lng], z), world_y(m[:lat], z) ]
    end

    lats = @marker_points.map { |m| m[:lat] }
    lngs = @marker_points.map { |m| m[:lng] }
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

    fetched_bytes = fetch_tile_bytes_pool(coords, zoom)

    grid_w = (max_tx - min_tx + 1) * TILE_SIZE
    grid_h = (max_ty - min_ty + 1) * TILE_SIZE
    bg_rgb = @config[:dark_badge] ? [ 34, 38, 46 ] : [ 229, 233, 236 ]
    grid = (Vips::Image.black(grid_w, grid_h, bands: 3) + bg_rgb).cast(:uchar).copy(interpretation: :srgb).copy_memory

    decoded_count = 0
    grid = grid.mutate do |mutable|
      coords.each do |tx, ty, _|
        raw = fetched_bytes[[ tx, ty ]]
        next unless raw

        tile = decode_composite_tile(raw[:base], raw[:overlays])
        next unless tile

        decoded_count += 1
        ox = (tx - min_tx) * TILE_SIZE
        oy = (ty - min_ty) * TILE_SIZE
        mutable.draw_image!(tile, ox, oy)
      end
    end

    raise "No map tiles could be fetched" if decoded_count.zero?

    crop_x = (top_left_x - (min_tx * TILE_SIZE)).round.clamp(0, [ grid_w - WIDTH, 0 ].max)
    crop_y = (top_left_y - (min_ty * TILE_SIZE)).round.clamp(0, [ grid_h - HEIGHT, 0 ].max)
    grid.crop(crop_x, crop_y, WIDTH, HEIGHT).copy_memory
  end

  def fetch_tile_bytes_pool(coords, zoom)
    return {} if coords.empty?

    queue = Queue.new
    coords.each { |item| queue << item }

    fetched = {}
    mutex = Mutex.new
    worker_count = [ MAX_TILE_FETCH_THREADS, coords.size ].min
    workers = Array.new(worker_count) do
      Thread.new do
        loop do
          item = begin
            queue.pop(true)
          rescue ThreadError
            nil
          end
          break unless item

          tx, ty, wrapped_tx = item
          raw = fetch_tile_bytes(zoom, wrapped_tx, ty)
          mutex.synchronize { fetched[[ tx, ty ]] = raw } if raw
        end
      end
    end
    workers.each(&:join)
    fetched
  end

  def fetch_tile_bytes(zoom, x, y)
    base_bytes = http_get(format(@config[:urls].first, z: zoom, x: x, y: y))
    return nil if base_bytes.nil? || base_bytes.empty?

    overlays = @config[:urls].drop(1).filter_map do |overlay_template|
      ov_bytes = http_get(format(overlay_template, z: zoom, x: x, y: y))
      ov_bytes if ov_bytes && !ov_bytes.empty?
    end

    { base: base_bytes, overlays: overlays }
  rescue StandardError
    nil
  end

  def decode_composite_tile(base_bytes, overlay_bytes_list)
    tile = Vips::Image.new_from_buffer(base_bytes, "")
    tile = tile.extract_band(0, n: 3) if tile.bands > 3
    tile = tile.bandjoin([ tile, tile ]) if tile.bands == 1

    overlay_bytes_list.each do |ov_bytes|
      ov = Vips::Image.new_from_buffer(ov_bytes, "")
      tile = tile.composite(ov, :over).extract_band(0, n: 3)
    rescue StandardError
      next
    end

    tile.cast(:uchar).copy(interpretation: :srgb).copy_memory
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
    pins = @marker_points.map do |m|
      {
        x: (world_x(m[:lng], zoom) - top_left_x).round,
        y: (world_y(m[:lat], zoom) - top_left_y).round,
        rgb: hex_to_rgb(m[:hex])
      }
    end.select { |p| p[:x].between?(10, WIDTH - 10) && p[:y].between?(10, HEIGHT - 10) }
       .first(MAX_PREVIEW_PINS)
       .sort_by { |p| p[:y] }

    return canvas if pins.empty?

    # Cache supersampled 2x RGBA pin stamps per color and composite all pins in one flat libvips call
    pin_stamps = {}
    overlays = []
    xs = []
    ys = []
    pins.each do |pin|
      stamp = (pin_stamps[pin[:rgb]] ||= build_pin_stamp(pin[:rgb]))
      overlays << stamp
      xs << (pin[:x] - (stamp.width / 2))
      ys << (pin[:y] - stamp.height + 6)
    end

    canvas.composite(overlays, :over, x: xs, y: ys).extract_band(0, n: 3).copy_memory
  end

  def build_pin_stamp(rgb)
    # Render at 2x resolution then downsample for smooth antialiased edges
    w = 96
    h = 124
    cx = 48
    cy = 44

    # Soft ground shadow
    shadow_alpha = Vips::Image.black(w, h).mutate do |m|
      m.draw_circle!(110, cx, 108, 22, fill: true)
    end.gaussblur(5.0).copy_memory
    shadow = solid_rgba(w, h, [ 15, 23, 42 ], shadow_alpha)

    # White outer border (teardrop = circle + tapered stem)
    outer = Vips::Image.black(w, h).mutate do |m|
      m.draw_circle!(255, cx, cy, 36, fill: true)
      (0..54).each do |dy|
        r = [ (34.0 * (1.0 - (dy / 56.0) ** 0.85)).round, 2 ].max
        m.draw_circle!(255, cx, cy + 12 + dy, r, fill: true)
      end
    end
    white_pin = solid_rgba(w, h, [ 255, 255, 255 ], outer)

    # Colored inner teardrop
    inner = Vips::Image.black(w, h).mutate do |m|
      m.draw_circle!(255, cx, cy, 29, fill: true)
      (0..45).each do |dy|
        r = [ (27.0 * (1.0 - (dy / 47.0) ** 0.85)).round, 1 ].max
        m.draw_circle!(255, cx, cy + 12 + dy, r, fill: true)
      end
    end
    colored_pin = solid_rgba(w, h, rgb, inner)

    # Crisp white center dot
    dot_alpha = Vips::Image.black(w, h).mutate do |m|
      m.draw_circle!(255, cx, cy, 11, fill: true)
    end
    dot = solid_rgba(w, h, [ 255, 255, 255 ], dot_alpha)

    shadow.composite([ white_pin, colored_pin, dot ], :over)
          .resize(0.5, kernel: :lanczos3)
          .copy_memory
  end

  def draw_title_badge(canvas)
    title_str = ERB::Util.html_escape(truncate_text(@title, 38))
    spots_label = @marker_points.size == 1 ? "1 spot" : "#{@marker_points.size} spots"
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

    card = solid_rgba(card_w, card_h, bg_rgb, 240).copy_memory.mutate do |m|
      # 2px border
      m.draw_rect!(border_rgb + [ 255 ], 0, 0, card_w, 2, fill: true)
      m.draw_rect!(border_rgb + [ 255 ], 0, card_h - 2, card_w, 2, fill: true)
      m.draw_rect!(border_rgb + [ 255 ], 0, 0, 2, card_h, fill: true)
      m.draw_rect!(border_rgb + [ 255 ], card_w - 2, 0, 2, card_h, fill: true)

      # Vermilion accent bar on the left edge of the card
      m.draw_rect!([ 194, 65, 45, 255 ], 0, 0, 6, card_h, fill: true)

      # Small vermilion pin dot
      m.draw_circle!([ 194, 65, 45, 255 ], 34, 42, 11, fill: true)
      m.draw_circle!([ 255, 255, 255, 255 ], 34, 42, 4, fill: true)
    end

    # Composite title and subtitle text onto card
    title_img = solid_rgba(title_mask.width, title_mask.height, title_rgb, title_mask)
    sub_img = solid_rgba(sub_mask.width, sub_mask.height, sub_rgb, sub_mask)
    card = card.composite([ title_img, sub_img ], :over, x: [ 60, 60 ], y: [ 18, 50 ]).copy_memory

    # Subtle drop shadow behind card
    shadow = solid_rgba(card_w, card_h, [ 15, 23, 42 ], 65).copy_memory
    canvas.composite(
      [ shadow, card ],
      :over,
      x: [ 40, 34 ],
      y: [ HEIGHT - card_h - 28, HEIGHT - card_h - 34 ]
    ).extract_band(0, n: 3).copy_memory
  end

  def solid_rgba(width, height, rgb, alpha)
    rgb_img = (Vips::Image.black(width, height, bands: 3) + rgb).cast(:uchar).copy(interpretation: :srgb)
    alpha_img = if alpha.is_a?(Vips::Image)
      alpha.cast(:uchar)
    else
      (Vips::Image.black(width, height) + alpha).cast(:uchar)
    end
    rgb_img.bandjoin(alpha_img).copy(interpretation: :srgb).copy_memory
  end

  def render_via_subprocess(tmp_path)
    script_path = Rails.root.join("bin", "render_map_preview").to_s
    payload = JSON.generate(
      title: @title,
      basemap: @basemap,
      markers: @marker_points
    )

    in_r, in_w = IO.pipe
    err_r, err_w = IO.pipe
    err_chunks = +""
    pid = Process.spawn(
      { "VIPS_CONCURRENCY" => "1" },
      RbConfig.ruby,
      script_path,
      tmp_path.to_s,
      in: in_r,
      out: File::NULL,
      err: err_w
    )
    in_r.close
    err_w.close

    in_w.write(payload)
    in_w.close

    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + SUBPROCESS_TIMEOUT_SECONDS
    status = nil
    loop do
      err_chunks << drain_nonblock(err_r)
      _, status = Process.waitpid2(pid, Process::WNOHANG)
      break if status

      if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        begin
          Process.kill("KILL", pid)
        rescue Errno::ESRCH
          nil
        end
        Process.waitpid2(pid)
        raise "MapPreviewRenderer subprocess timed out after #{SUBPROCESS_TIMEOUT_SECONDS}s"
      end
      sleep 0.02
    end
    err_chunks << (err_r.read || "")

    unless status.success? && tmp_path.exist? && tmp_path.size >= 100
      raise "MapPreviewRenderer subprocess failed (status=#{status.exitstatus}): #{err_chunks.strip}"
    end
  ensure
    in_r&.close unless in_r&.closed?
    in_w&.close unless in_w&.closed?
    err_r&.close unless err_r&.closed?
    err_w&.close unless err_w&.closed?
  end

  def drain_nonblock(io)
    buf = +""
    loop do
      buf << io.read_nonblock(4096)
    end
  rescue IO::WaitReadable, EOFError
    buf
  end

  def truncate_text(str, max_len)
    s = str.to_s
    s.length > max_len ? "#{s[0, max_len - 3]}..." : s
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
