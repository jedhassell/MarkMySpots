# Idempotent converter & importer for legacy Mark My Spots MySQL NDJSON exports.
#
# Usage:
#   bundle exec rails runner script/import_legacy_data.rb /path/to/export_dir

require "json"
require "set"
require "time"
require "bcrypt"
require "nokogiri"
require "erb"

export_dir = ARGV[0]
abort "Usage: bundle exec rails runner script/import_legacy_data.rb <export_dir>" if export_dir.blank? || !Dir.exist?(export_dir)

maps_file = File.join(export_dir, "legacy_maps.ndjson")
markers_file = File.join(export_dir, "legacy_markers.ndjson")
views_file = File.join(export_dir, "legacy_views.ndjson")

[ maps_file, markers_file, views_file ].each do |path|
  abort "Missing export file: #{path}" unless File.exist?(path)
end

GOOGLE_MAPS_HREF_RE = %r{maps\.google\.com|google\.com/maps|maps\.app\.goo\.gl}i
GOOGLE_MAPS_TEXT_RE = /\A(?:view on|open in) google maps\z/i
RICH_TAG_SELECTOR = "a, img, ul, ol, i, em"

def normalize_legacy_slug(raw)
  ActiveSupport::Inflector.transliterate(raw.to_s.strip)
    .downcase
    .gsub(/[^a-z0-9\-_]+/, "-")
    .gsub(/-{2,}/, "-")
    .gsub(/\A[-_]+|[-_]+\z/, "")
end

def derive_title(raw_slug)
  cleaned = raw_slug.to_s.strip
  return "Legacy Example Map" if cleaned.downcase == "example"

  if cleaned.match?(/[[:upper:]\s]|[^\x00-\x7F]/)
    cleaned.truncate(120)
  else
    cleaned.tr("-_", " ").squish.gsub(/\b[a-z]/, &:upcase).truncate(120)
  end
end

def clean_empty_nodes!(node)
  node.css("div, p, span, b, strong, i, em").each do |el|
    next if el.at_css("img, a").present?

    el.remove if el.text.squish.empty? && el.css("br").size <= 1
  end
end

def trim_leading_breaks!(frag)
  while (first = frag.children.first)
    if first.text? && first.text.strip.empty?
      first.remove
    elsif first.name == "br"
      first.remove
    else
      break
    end
  end
end

def extract_text_lines(frag)
  clone = frag.dup
  clone.css("br").each { |br| br.replace("\n") }
  clone.css("div, p, li, h1, h2, h3").each do |blk|
    blk.add_next_sibling(Nokogiri::XML::Text.new("\n", clone.document))
  end

  clone.text
    .split(/\r?\n/)
    .map { |line| line.gsub(/\u00a0/, " ").squish }
    .reject(&:blank?)
end

def parse_legacy_info(raw_info)
  return { title: "Pinned Spot", address: nil, content_html: nil } if raw_info.blank?

  frag = Nokogiri::HTML::DocumentFragment.parse(raw_info.to_s)

  # Remove redundant legacy "View on Google Maps" links since modern_maps renders its own button
  frag.css("a").each do |a|
    is_gmaps_class = a["class"].to_s.split.include?("view_google_maps")
    is_gmaps_href = a["href"].to_s.match?(GOOGLE_MAPS_HREF_RE) && a.text.squish.match?(GOOGLE_MAPS_TEXT_RE)
    a.remove if is_gmaps_class || is_gmaps_href
  end
  clean_empty_nodes!(frag)

  # 1. Extract spot title
  title = nil
  if (place_node = frag.at_css("#place-displayname, .title")) && place_node.text.squish.present?
    title = place_node.text.squish
    place_node.remove
  else
    trim_leading_breaks!(frag)
    if (first = frag.children.first)
      if first.text?
        lines = first.text.split(/\r?\n/, 2)
        title = lines[0].to_s.squish
        if lines[1].present?
          first.content = lines[1]
        else
          first.remove
        end
      else
        title = first.text.squish
        first.remove
      end
    end
  end

  title = "Pinned Spot" if title.blank?
  title = title.truncate(150)

  trim_leading_breaks!(frag)
  clean_empty_nodes!(frag)

  # 2. Extract address or rich notes from remaining content
  remaining_lines = extract_text_lines(frag).reject { |line| line.casecmp("Interesting Spot").zero? }
  has_rich = frag.at_css(RICH_TAG_SELECTOR).present? || (remaining_lines.size > 2 && frag.at_css("b, strong").present?)

  if has_rich
    content_html = frag.to_html.strip.presence
    return { title: title, address: nil, content_html: content_html }
  end

  # Deduplicate consecutive prefix address lines (e.g. "Weißenbach 4" followed by "Weißenbach 4, 78141...")
  deduped = []
  remaining_lines.each do |line|
    if deduped.any? && line.downcase.start_with?(deduped.last.downcase)
      deduped[-1] = line
    else
      deduped << line
    end
  end

  if deduped.empty?
    { title: title, address: nil, content_html: nil }
  elsif deduped.size == 1 && deduped.first.length <= 255
    { title: title, address: deduped.first, content_html: nil }
  else
    html = deduped.map { |line| "<div>#{ERB::Util.html_escape(line)}</div>" }.join
    { title: title, address: nil, content_html: html }
  end
end

legacy_to_new_map_id = {}
newly_imported_map_ids = Set.new
seen_slugs_in_batch = Set.new
stats = Hash.new(0)
remapped_slugs = []

puts "Importing legacy maps..."
File.foreach(maps_file, chomp: true) do |line|
  next if line.blank?

  row = JSON.parse(line)
  legacy_id = row["id"].to_i
  raw_slug = row["slug"].to_s.strip
  if raw_slug.empty?
    stats[:maps_skipped_empty] += 1
    next
  end

  base_slug = raw_slug.downcase == "example" ? "legacy-example" : normalize_legacy_slug(raw_slug)
  base_slug = "map-#{legacy_id}" if base_slug.length < 2
  base_slug = base_slug.slice(0, 80).gsub(/\A[-_]+|[-_]+\z/, "")
  base_slug = "map-#{legacy_id}" if base_slug.length < 2

  candidate = base_slug
  if Map::RESERVED_SLUGS.include?(candidate) || seen_slugs_in_batch.include?(candidate)
    suffix = "-#{legacy_id}"
    candidate = "#{base_slug.slice(0, 80 - suffix.length)}#{suffix}"
  end
  seen_slugs_in_batch.add(candidate)

  if (existing = Map.find_by(slug: candidate))
    legacy_to_new_map_id[legacy_id] = existing.id
    stats[:maps_skipped_existing] += 1
    next
  end

  title = derive_title(raw_slug)
  created_at = Time.iso8601(row["created_at"])
  updated_at = Time.iso8601(row["updated_at"])

  map = Map.new(
    title: title,
    slug: candidate,
    basemap: "voyager"
  )
  map.edit_secret = row["map_key"] if row["map_key"].to_s.strip.present?
  map.save!
  map.update_columns(created_at: created_at, updated_at: updated_at)

  legacy_to_new_map_id[legacy_id] = map.id
  newly_imported_map_ids.add(map.id)
  stats[:maps_imported] += 1
  remapped_slugs << "#{raw_slug.inspect} -> /#{candidate}" if candidate != raw_slug
end

puts "Importing legacy markers..."
File.foreach(markers_file, chomp: true) do |line|
  next if line.blank?

  row = JSON.parse(line)
  new_map_id = legacy_to_new_map_id[row["map_id"].to_i]
  unless new_map_id && newly_imported_map_ids.include?(new_map_id)
    stats[:markers_skipped] += 1
    next
  end

  parsed = parse_legacy_info(row["info"])
  created_at = Time.iso8601(row["created_at"])
  updated_at = Time.iso8601(row["updated_at"])

  marker = Marker.new(
    map_id: new_map_id,
    title: parsed[:title],
    address: parsed[:address],
    latitude: row["latitude"],
    longitude: row["longitude"],
    color: "coral",
    icon: "pin"
  )
  marker.content = parsed[:content_html] if parsed[:content_html].present?
  marker.save!
  marker.update_columns(created_at: created_at, updated_at: updated_at)

  stats[:markers_imported] += 1
  stats[:markers_with_rich_notes] += 1 if parsed[:content_html].present?
end

puts "Importing legacy views..."
view_batch = []
File.foreach(views_file, chomp: true) do |line|
  next if line.blank?

  row = JSON.parse(line)
  new_map_id = legacy_to_new_map_id[row["map_id"].to_i]
  unless new_map_id && newly_imported_map_ids.include?(new_map_id)
    stats[:views_skipped] += 1
    next
  end

  view_batch << {
    map_id: new_map_id,
    ip_address: row["ip"],
    created_at: Time.iso8601(row["created_at"]),
    updated_at: Time.iso8601(row["updated_at"])
  }

  if view_batch.size >= 1000
    MapView.insert_all!(view_batch)
    stats[:views_imported] += view_batch.size
    view_batch.clear
  end
end

if view_batch.any?
  MapView.insert_all!(view_batch)
  stats[:views_imported] += view_batch.size
end

puts "Updating cached view counts..."
newly_imported_map_ids.each do |map_id|
  Map.reset_counters(map_id, :map_views)
end

puts "\n=== Legacy Import Complete ==="
puts "Maps imported:          #{stats[:maps_imported]}"
puts "Maps skipped (existing):#{stats[:maps_skipped_existing]}"
puts "Maps skipped (empty):   #{stats[:maps_skipped_empty]}"
puts "Markers imported:       #{stats[:markers_imported]} (#{stats[:markers_with_rich_notes]} with notes)"
puts "Markers skipped:        #{stats[:markers_skipped]}"
puts "Views imported:         #{stats[:views_imported]}"
puts "Views skipped (orphan): #{stats[:views_skipped]}"
puts "Slug remappings (#{remapped_slugs.size} total):"
remapped_slugs.first(15).each { |msg| puts "  #{msg}" }
puts "  ... and #{remapped_slugs.size - 15} more" if remapped_slugs.size > 15
