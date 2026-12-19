# frozen_string_literal: true

require "digest"
require "erb"
require "json"
require "net/http"
require "pathname"
require "stringio"
require "uri"
require "zip"

class MapBatchImporter
  Result = Struct.new(
    :created_map,
    :map_slug,
    :map_title,
    :created_spots,
    :skipped_spots,
    :attached_photos,
    :failed_photos,
    :updated_existing,
    :skipped_existing,
    :warnings,
    :total_markers,
    :preview_cache_key,
    :dry_run,
    keyword_init: true
  )

  MAX_PHOTO_BYTES = Marker::MAX_PHOTO_SIZE
  MIN_PHOTO_BYTES = 64
  ALLOWED_EXT_BY_CONTENT_TYPE = {
    "image/jpeg" => "jpg",
    "image/png" => "png",
    "image/webp" => "webp",
    "image/gif" => "gif"
  }.freeze

  def self.import!(source_path, **options)
    new(source_path, **options).import!
  end

  def initialize(source_path, slug: nil, title: nil, description: nil, basemap: nil, edit_secret: nil,
                 include_groups: [], download_remote_photos: true, dry_run: false)
    @source_path = Pathname.new(source_path.to_s).expand_path
    @slug_override = slug&.to_s&.strip.presence
    @title_override = title&.to_s&.strip.presence
    @description_override = description&.to_s&.strip.presence
    @basemap_override = basemap&.to_s&.strip.presence
    @edit_secret = edit_secret&.to_s&.strip.presence
    @include_groups = Array(include_groups).map(&:to_s).reject(&:blank?)
    @download_remote_photos = download_remote_photos
    @dry_run = dry_run
  end

  def import!
    raise ArgumentError, "Import source not found: #{@source_path}" unless @source_path.exist?

    load_package do |payload, base_dir, reader|
      run_import(payload, base_dir, reader)
    end
  end

  private

  def load_package
    if @source_path.directory?
      json_file = find_json_in_dir(@source_path)
      raise ArgumentError, "No batch JSON file found in #{@source_path}" unless json_file

      payload = JSON.parse(File.read(json_file, encoding: "UTF-8"))
      base_dir = json_file.dirname.relative_path_from(@source_path).to_s
      base_dir = "" if base_dir == "."
      reader = ->(rel_path) { read_from_dir(@source_path, base_dir, rel_path) }
      yield(payload, base_dir, reader)
    elsif @source_path.extname.downcase == ".zip"
      Zip::File.open(@source_path.to_s) do |zip|
        json_entry = find_json_in_zip(zip)
        raise ArgumentError, "No batch JSON file found in #{@source_path}" unless json_entry

        payload = JSON.parse(json_entry.get_input_stream.read.force_encoding("UTF-8"))
        base_dir = File.dirname(json_entry.name)
        base_dir = "" if base_dir == "."
        reader = ->(rel_path) { read_from_zip(zip, base_dir, rel_path) }
        yield(payload, base_dir, reader)
      end
    else
      payload = JSON.parse(File.read(@source_path, encoding: "UTF-8"))
      root_dir = @source_path.dirname
      reader = ->(rel_path) { read_from_dir(root_dir, "", rel_path) }
      yield(payload, "", reader)
    end
  end

  def find_json_in_dir(dir)
    candidates = Dir.glob(dir.join("*.json")).reject { |p| File.basename(p).start_with?(".") }
    candidates += Dir.glob(dir.join("*", "*.json")).reject { |p| File.basename(p).start_with?(".") } if candidates.empty?

    preferred = candidates.find { |p| File.basename(p) == "batch.json" } ||
                candidates.find { |p| File.basename(p).end_with?("-batch.json") } ||
                candidates.first
    preferred ? Pathname.new(preferred) : nil
  end

  def find_json_in_zip(zip)
    entries = zip.entries.reject do |e|
      e.directory? || e.name.start_with?("__MACOSX/") || File.basename(e.name).start_with?(".")
    end
    json_entries = entries.select { |e| e.name.downcase.end_with?(".json") }
                          .sort_by { |e| [ e.name.count("/"), e.name ] }

    json_entries.find { |e| File.basename(e.name) == "batch.json" } ||
      json_entries.find { |e| File.basename(e.name).end_with?("-batch.json") } ||
      json_entries.first
  end

  def normalize_rel_path(rel_path)
    raw = rel_path.to_s.strip.tr("\\", "/")
    return nil if raw.empty? || raw.include?("\0") || raw.start_with?("/")

    cleaned = Pathname.new(raw).cleanpath.to_s
    return nil if cleaned == "." || cleaned == ".." || cleaned.start_with?("../", "/")

    cleaned
  end

  def read_from_dir(root_dir, base_dir, rel_path)
    cleaned = normalize_rel_path(rel_path)
    return nil unless cleaned

    candidates = []
    candidates << File.join(base_dir, cleaned) unless base_dir.empty?
    candidates << cleaned

    root_real = root_dir.realpath
    candidates.each do |candidate|
      full = root_dir.join(candidate)
      next unless full.file?

      real = full.realpath
      next unless real == root_real || real.to_s.start_with?("#{root_real}/")

      return File.binread(real)
    end
    nil
  end

  def read_from_zip(zip, base_dir, rel_path)
    cleaned = normalize_rel_path(rel_path)
    return nil unless cleaned

    candidates = []
    candidates << File.join(base_dir, cleaned) unless base_dir.empty?
    candidates << cleaned

    candidates.each do |candidate|
      entry = zip.find_entry(candidate)
      next if entry.nil? || entry.directory? || entry.name.start_with?("__MACOSX/")

      return entry.get_input_stream.read
    end
    nil
  end

  def run_import(payload, _base_dir, reader)
    map_meta = payload["map"].is_a?(Hash) ? payload["map"] : {}
    raw_slug = @slug_override || map_meta["slug"] || payload["map_slug"]
    raw_title = @title_override || map_meta["title"] || payload["map_title"] || raw_slug&.titleize
    raw_desc = @description_override || map_meta["description"] || payload["map_description"]
    raw_basemap = @basemap_override || map_meta["basemap"] || payload["basemap"] || "voyager"
    basemap = Map::BASEMAPS.key?(raw_basemap) ? raw_basemap : "voyager"

    raise ArgumentError, "Map slug or title is required (pass --slug or include map.slug/map_slug in JSON)" if raw_slug.blank? && raw_title.blank?

    normalized_slug = raw_slug.present? ? raw_slug.to_s.parameterize : nil
    map = normalized_slug ? Map.find_by(slug: normalized_slug) : nil
    created_map = map.nil?

    if created_map
      map = Map.new(
        slug: normalized_slug,
        title: raw_title || normalized_slug.titleize,
        description: raw_desc.presence,
        basemap: basemap
      )
      map.edit_secret = @edit_secret if @edit_secret.present?
      map.save! unless @dry_run
    end

    spots = Array(payload["new_spots"]).dup
    @include_groups.each do |group_key|
      spots.concat(Array(payload[group_key]))
      spots.concat(Array(payload.dig("optional_spots", group_key)))
    end

    existing = map.persisted? ? map.markers.includes(:rich_text_content).to_a : []
    by_title = existing.each_with_object({}) { |mk, h| h[norm_title(mk.title)] = mk }
    by_addr = existing.each_with_object({}) do |mk, h|
      key = norm_addr(mk.address)
      h[key] = mk if key.present?
    end

    warnings = []
    created_spots = 0
    skipped_spots = 0
    attached_photos = 0
    failed_photos = 0

    spots.each_with_index do |spot, idx|
      next unless spot.is_a?(Hash)

      spot_title = (spot["name"] || spot["title"]).to_s.strip
      if spot_title.blank?
        skipped_spots += 1
        warnings << "Spot ##{idx}: missing name/title"
        next
      end

      coords = extract_coordinates(spot)
      unless coords
        skipped_spots += 1
        warnings << "#{spot_title}: missing or invalid latitude/longitude"
        next
      end

      clean_addr = clean_address(spot["address"])
      t_key = norm_title(spot_title)
      a_key = norm_addr(clean_addr)
      if by_title.key?(t_key) || (a_key.present? && by_addr.key?(a_key))
        skipped_spots += 1
        next
      end

      photo_blobs = resolve_spot_photos(spot, reader, spot_title, warnings)
      failed_photos += photo_blobs[:failed]

      color = spot["color"].to_s.strip
      color = "coral" unless Marker::COLORS.key?(color)
      icon = spot["icon"].to_s.strip
      icon = "pin" unless Marker::ICONS.key?(icon)

      marker = map.markers.build(
        title: spot_title.truncate(150, omission: ""),
        address: clean_addr.presence&.truncate(255, omission: ""),
        latitude: coords[0],
        longitude: coords[1],
        color: color,
        icon: icon,
        content: build_content_html(spot)
      )

      if @dry_run
        created_spots += 1
        attached_photos += photo_blobs[:files].size
        by_title[t_key] = marker
        by_addr[a_key] = marker if a_key.present?
        next
      end

      photo_blobs[:files].each do |photo|
        marker.photos.attach(
          io: StringIO.new(photo[:bytes]),
          filename: photo[:filename],
          content_type: photo[:content_type]
        )
      end

      marker.save!
      created_spots += 1
      attached_photos += photo_blobs[:files].size
      by_title[t_key] = marker
      by_addr[a_key] = marker if a_key.present?
    end

    updated_existing = 0
    skipped_existing = 0

    Array(payload["existing_spot_updates"]).each do |upd|
      next unless upd.is_a?(Hash)

      target_name = upd["match_name"] || upd["name"] || upd["title"]
      marker = by_title[norm_title(target_name)]
      unless marker
        skipped_existing += 1
        warnings << "Update target not found: #{target_name}"
        next
      end

      append_text = upd["description_append"].to_s.strip
      if append_text.blank?
        skipped_existing += 1
        next
      end

      plain = marker.content.to_plain_text.downcase
      users = upd["reddit_user"].to_s.split(",").map { |u| u.strip.downcase }.reject(&:blank?)
      items = upd["recommended_item"].to_s.split(";").map { |i| i.strip.downcase }.reject(&:blank?)
      already_covered = if users.any? || items.any?
        users.all? { |u| plain.include?(u) } && items.all? { |i| plain.include?(i) }
      else
        plain.include?(append_text.downcase)
      end

      if already_covered
        skipped_existing += 1
        next
      end

      unless @dry_run
        existing_html = marker.content.body.to_html.to_s
        escaped_append = ERB::Util.html_escape(append_text)
        new_html = if existing_html.match?(%r{</div>\s*\z})
          existing_html.sub(%r{</div>\s*\z}, "<br>#{escaped_append}</div>")
        elsif existing_html.strip.empty?
          "<div>#{escaped_append}</div>"
        else
          "<div>#{existing_html}<br>#{escaped_append}</div>"
        end
        marker.update!(content: new_html)
      end
      updated_existing += 1
    end

    map.reload if map.persisted?

    Result.new(
      created_map: created_map,
      map_slug: map.slug || normalized_slug,
      map_title: map.title,
      created_spots: created_spots,
      skipped_spots: skipped_spots,
      attached_photos: attached_photos,
      failed_photos: failed_photos,
      updated_existing: updated_existing,
      skipped_existing: skipped_existing,
      warnings: warnings,
      total_markers: map.persisted? ? map.markers.count : created_spots,
      preview_cache_key: map.persisted? ? map.preview_cache_key : nil,
      dry_run: @dry_run
    )
  end

  def extract_coordinates(spot)
    raw_lat = spot["latitude"] || spot["lat"]
    raw_lng = spot["longitude"] || spot["lng"]
    return nil if raw_lat.nil? || raw_lng.nil? || raw_lat.to_s.strip.empty? || raw_lng.to_s.strip.empty?

    lat = Float(raw_lat).round(6)
    lng = Float(raw_lng).round(6)
    return nil unless lat.between?(-90.0, 90.0) && lng.between?(-180.0, 180.0)
    return nil if lat.zero? && lng.zero?

    [ lat, lng ]
  rescue ArgumentError, TypeError
    nil
  end

  def clean_address(address)
    address.to_s.sub(/,?\s*(USA|United States)\s*\z/i, "").strip
  end

  def build_content_html(spot)
    explicit = spot["content_html"].to_s.strip
    return explicit unless explicit.empty?

    parts = []
    desc = spot["description"].to_s.strip
    parts << ERB::Util.html_escape(desc) unless desc.empty?

    rec = spot["recommended_item"].to_s.strip
    if !rec.empty? && !desc.downcase.start_with?("must order", "must-order")
      parts << "<strong>Must order:</strong> #{ERB::Util.html_escape(rec)}"
    end

    hours = spot["hours"].to_s.strip
    parts << "<strong>Hours:</strong> #{ERB::Util.html_escape(hours)}" unless hours.empty?

    return "" if parts.empty?

    "<div>#{parts.join("<br>")}</div>"
  end

  def resolve_spot_photos(spot, reader, spot_title, warnings)
    files = []
    failed = 0

    local_candidates = []
    if spot["photos"].is_a?(Array)
      local_candidates.concat(spot["photos"].map(&:to_s))
    end
    single_local = spot["image_path"].presence || spot["photo_path"].presence
    local_candidates << single_local if single_local.present?
    local_candidates = local_candidates.map(&:strip).reject(&:blank?).uniq

    if local_candidates.any?
      local_candidates.each do |rel|
        bytes = reader.call(rel)
        ctype = detect_image_type(bytes)
        if bytes && ctype
          files << {
            bytes: bytes,
            content_type: ctype,
            filename: safe_filename(File.basename(rel), ctype)
          }
        else
          failed += 1
          warnings << "#{spot_title}: invalid or missing bundled photo (#{rel})"
        end
      end
      return { files: files, failed: failed } if files.any?
    end

    remote_url = spot["image_url"].to_s.strip
    if @download_remote_photos && remote_url.present?
      bytes, ctype, err = download_image(remote_url)
      if bytes && ctype
        files << {
          bytes: bytes,
          content_type: ctype,
          filename: safe_filename("#{spot_title.parameterize}.#{ALLOWED_EXT_BY_CONTENT_TYPE[ctype]}", ctype)
        }
      else
        failed += 1
        warnings << "#{spot_title}: remote image failed (#{err})"
      end
    end

    { files: files, failed: failed }
  end

  def detect_image_type(bytes)
    return nil if bytes.nil? || bytes.bytesize < MIN_PHOTO_BYTES || bytes.bytesize > MAX_PHOTO_BYTES

    b = bytes.b
    if b.start_with?("\xFF\xD8\xFF".b)
      "image/jpeg"
    elsif b.start_with?("\x89PNG\r\n\x1A\n".b)
      "image/png"
    elsif b.byteslice(0, 4) == "RIFF".b && b.byteslice(8, 4) == "WEBP".b
      "image/webp"
    elsif b.start_with?("GIF87a".b) || b.start_with?("GIF89a".b)
      "image/gif"
    end
  end

  def safe_filename(name, content_type)
    ext = ALLOWED_EXT_BY_CONTENT_TYPE.fetch(content_type, "jpg")
    base = File.basename(name.to_s, ".*").parameterize
    base = "photo" if base.empty?
    "#{base}.#{ext}"
  end

  def download_image(raw_url, limit = 5)
    clean_url = raw_url.to_s.split("#", 2).first.strip
    uri = URI.parse(clean_url)
    return [ nil, nil, "invalid URI scheme" ] unless uri.is_a?(URI::HTTP) || uri.is_a?(URI::HTTPS)

    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = 5
    http.read_timeout = 12

    req = Net::HTTP::Get.new(uri.request_uri)
    req["User-Agent"] = "Mozilla/5.0 (compatible; MarkMySpotsImporter/1.0)"
    req["Accept"] = "image/jpeg,image/png,image/webp,image/gif,*/*;q=0.8"
    res = http.request(req)

    case res
    when Net::HTTPSuccess
      ctype = detect_image_type(res.body)
      return [ nil, nil, "unsupported or invalid size (#{res["content-type"]}, #{res.body&.bytesize}B)" ] unless ctype

      [ res.body, ctype, nil ]
    when Net::HTTPRedirection
      return [ nil, nil, "too many redirects" ] if limit <= 1 || res["location"].blank?

      download_image(URI.join(uri, res["location"]).to_s, limit - 1)
    else
      [ nil, nil, "HTTP #{res.code}" ]
    end
  rescue StandardError => e
    [ nil, nil, e.message ]
  end

  def norm_title(str)
    str.to_s.downcase.gsub(/[\u2018\u2019`]/, "'").gsub(/[^a-z0-9]+/, " ").strip
  end

  def norm_addr(str)
    clean_address(str).downcase.gsub(/[^a-z0-9]+/, " ").strip
  end
end
