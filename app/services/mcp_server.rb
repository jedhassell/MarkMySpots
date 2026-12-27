# frozen_string_literal: true

require "erb"
require "json"
require "stringio"
require "uri"

class McpServer
  SUPPORTED_PROTOCOL_VERSIONS = %w[
    2026-07-28
    2025-11-25
    2025-06-18
    2025-03-26
    2024-11-05
  ].freeze
  DEFAULT_PROTOCOL_VERSION = "2025-06-18"
  MAX_MARKERS_PER_CALL = 50
  MAX_GEOCODES_PER_CALL = 15
  MAX_PHOTOS_PER_MARKER = 5
  MAX_REMOTE_PHOTOS_PER_CALL = 15
  REQUEST_TIME_BUDGET_SECONDS = 20.0

  SERVER_INFO = {
    name: "mark-my-spots",
    title: "Mark My Spots",
    version: "1.0.0"
  }.freeze

  INSTRUCTIONS = "Create and manage interactive maps and pinned spots on Mark My Spots (no account required). Use create_map (which can also accept initial markers) or add_markers to pin places, and always include the returned map URL in your reply. Always include latitude and longitude for every marker directly — only call search_places when coordinates are genuinely unknown. Prefer photo_urls over photos_base64 when attaching photos."

  PHOTOS_BASE64_SCHEMA = {
    type: "array",
    maxItems: MAX_PHOTOS_PER_MARKER,
    items: {
      type: "object",
      required: %w[data],
      properties: {
        data: { type: "string", description: "Base64-encoded PNG, JPEG, WebP, or GIF image (or data URI). Max 5 MB decoded." },
        filename: { type: "string", description: "Optional filename hint." }
      }
    },
    description: "Fallback when no public URL is available (prefer photo_urls). Max 5 total photos per marker."
  }.freeze

  PHOTO_URLS_SCHEMA = {
    type: "array",
    maxItems: MAX_PHOTOS_PER_MARKER,
    items: { type: "string" },
    description: "Preferred: public http/https URLs to PNG, JPEG, WebP, or GIF images (downloaded server-side, max 10 MB each, max 5 total photos per marker)."
  }.freeze

  MARKER_ITEM_SCHEMA = {
    type: "object",
    required: %w[title latitude longitude],
    properties: {
      title: { type: "string", maxLength: 150, description: "Spot name." },
      address: { type: "string", maxLength: 255, description: "Street address or neighborhood/city." },
      latitude: { type: "number", minimum: -90, maximum: 90, description: "Latitude (-90 to 90). Required for fast, accurate pinning." },
      longitude: { type: "number", minimum: -180, maximum: 180, description: "Longitude (-180 to 180). Required for fast, accurate pinning." },
      notes: { type: "string", description: "Plain text notes or tips for this spot." },
      color: { type: "string", enum: Marker::COLORS.keys, description: "Pin color (default: coral)." },
      icon: { type: "string", enum: Marker::ICONS.keys, description: "Pin icon (default: pin)." },
      photo_urls: PHOTO_URLS_SCHEMA,
      photos_base64: PHOTOS_BASE64_SCHEMA
    }
  }.freeze

  NEAR_SCHEMA = {
    type: "object",
    required: %w[latitude longitude],
    properties: {
      latitude: { type: "number", minimum: -90, maximum: 90 },
      longitude: { type: "number", minimum: -180, maximum: 180 }
    },
    description: "Optional center coordinate to bias place geocoding near a city or region."
  }.freeze

  TOOLS = [
    {
      name: "create_map",
      title: "Create Map",
      description: "Create a new Mark My Spots interactive map, optionally with initial markers (up to 50). Returns the live map URL.",
      inputSchema: {
        type: "object",
        required: %w[title],
        properties: {
          title: { type: "string", maxLength: 120, description: "Map title." },
          description: { type: "string", maxLength: 500, description: "Short summary of the map." },
          slug: { type: "string", description: "Optional custom URL slug (lowercase letters, numbers, hyphens, underscores)." },
          basemap: { type: "string", enum: Map::BASEMAPS.keys, description: "Map style (default: voyager)." },
          edit_secret: { type: "string", description: "Optional Map Edit Key to restrict future edits. Never echoed back in responses." },
          creator_email: { type: "string", description: "Optional email to send the map link and a private Manage Map Key link." },
          near: NEAR_SCHEMA,
          markers: {
            type: "array",
            maxItems: MAX_MARKERS_PER_CALL,
            items: MARKER_ITEM_SCHEMA,
            description: "Optional initial spots to pin on the newly created map."
          }
        }
      },
      annotations: {
        readOnlyHint: false,
        destructiveHint: false,
        idempotentHint: false,
        openWorldHint: true
      }
    },
    {
      name: "get_map",
      title: "Get Map",
      description: "Fetch a map's details and all of its pinned markers by slug or full Mark My Spots URL.",
      inputSchema: {
        type: "object",
        required: %w[slug],
        properties: {
          slug: { type: "string", description: "Map slug or full Mark My Spots URL." }
        }
      },
      annotations: {
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
      }
    },
    {
      name: "update_map",
      title: "Update Map",
      description: "Update a map's title, description, or basemap style.",
      inputSchema: {
        type: "object",
        required: %w[slug],
        properties: {
          slug: { type: "string", description: "Map slug or full Mark My Spots URL." },
          edit_secret: { type: "string", description: "Map Edit Key (required if the map is protected)." },
          title: { type: "string", maxLength: 120 },
          description: { type: "string", maxLength: 500 },
          basemap: { type: "string", enum: Map::BASEMAPS.keys }
        }
      },
      annotations: {
        readOnlyHint: false,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
      }
    },
    {
      name: "add_markers",
      title: "Add Markers",
      description: "Add 1 to 50 markers to an existing map. Include latitude and longitude for every marker.",
      inputSchema: {
        type: "object",
        required: %w[slug markers],
        properties: {
          slug: { type: "string", description: "Map slug or full Mark My Spots URL." },
          edit_secret: { type: "string", description: "Map Edit Key (required if the map is protected)." },
          near: NEAR_SCHEMA,
          markers: {
            type: "array",
            minItems: 1,
            maxItems: MAX_MARKERS_PER_CALL,
            items: MARKER_ITEM_SCHEMA
          }
        }
      },
      annotations: {
        readOnlyHint: false,
        destructiveHint: false,
        idempotentHint: false,
        openWorldHint: true
      }
    },
    {
      name: "update_marker",
      title: "Update Marker",
      description: "Update fields or attach photos on an existing marker by map slug and marker_id.",
      inputSchema: {
        type: "object",
        required: %w[slug marker_id],
        properties: {
          slug: { type: "string", description: "Map slug or full Mark My Spots URL." },
          marker_id: { type: "integer", description: "ID of the marker to update." },
          edit_secret: { type: "string", description: "Map Edit Key (required if the map is protected)." },
          title: { type: "string", maxLength: 150 },
          address: { type: "string", maxLength: 255 },
          latitude: { type: "number", minimum: -90, maximum: 90 },
          longitude: { type: "number", minimum: -180, maximum: 180 },
          notes: { type: "string" },
          color: { type: "string", enum: Marker::COLORS.keys },
          icon: { type: "string", enum: Marker::ICONS.keys },
          photo_urls: PHOTO_URLS_SCHEMA,
          photos_base64: PHOTOS_BASE64_SCHEMA
        }
      },
      annotations: {
        readOnlyHint: false,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
      }
    },
    {
      name: "delete_marker",
      title: "Delete Marker",
      description: "Permanently delete a marker from a map.",
      inputSchema: {
        type: "object",
        required: %w[slug marker_id],
        properties: {
          slug: { type: "string", description: "Map slug or full Mark My Spots URL." },
          marker_id: { type: "integer", description: "ID of the marker to delete." },
          edit_secret: { type: "string", description: "Map Edit Key (required if the map is protected)." }
        }
      },
      annotations: {
        readOnlyHint: false,
        destructiveHint: true,
        idempotentHint: false,
        openWorldHint: false
      }
    },
    {
      name: "search_places",
      title: "Search Places",
      description: "Look up real-world place names, addresses, and coordinates before pinning markers.",
      inputSchema: {
        type: "object",
        required: %w[query],
        properties: {
          query: { type: "string", minLength: 2, description: "Place name or address to search." },
          near_latitude: { type: "number", minimum: -90, maximum: 90, description: "Optional latitude to bias results." },
          near_longitude: { type: "number", minimum: -180, maximum: 180, description: "Optional longitude to bias results." }
        }
      },
      annotations: {
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: true
      }
    }
  ].freeze

  def initialize(base_url:, geocoder: PlaceGeocoder, photo_loader: McpPhotoLoader, time_budget: REQUEST_TIME_BUDGET_SECONDS)
    @base_url = base_url.to_s.sub(%r{/+\z}, "")
    @geocoder = geocoder
    @photo_loader = photo_loader
    @time_budget = time_budget.to_f
  end

  def handle_message(payload)
    unless payload.is_a?(Hash) && payload["jsonrpc"] == "2.0" && payload["method"].is_a?(String) && payload["method"].present?
      return [ jsonrpc_error(payload.is_a?(Hash) ? payload["id"] : nil, -32600, "Invalid Request"), DEFAULT_PROTOCOL_VERSION ]
    end

    params = payload["params"].is_a?(Hash) ? payload["params"] : {}
    protocol_version = negotiate_protocol_version(params)
    is_notification = !payload.key?("id")
    return [ nil, protocol_version ] if is_notification

    id = payload["id"]
    response =
      case payload["method"]
      when "initialize"
        jsonrpc_result(id, {
          protocolVersion: protocol_version,
          capabilities: server_capabilities,
          serverInfo: SERVER_INFO,
          instructions: INSTRUCTIONS
        })
      when "server/discover"
        jsonrpc_result(id, {
          protocolVersion: protocol_version,
          supportedVersions: SUPPORTED_PROTOCOL_VERSIONS,
          capabilities: server_capabilities,
          serverInfo: SERVER_INFO,
          instructions: INSTRUCTIONS
        })
      when "ping"
        jsonrpc_result(id, {})
      when "tools/list"
        jsonrpc_result(id, { tools: TOOLS })
      when "tools/call"
        handle_tool_call(id, params)
      when "resources/list"
        jsonrpc_result(id, { resources: [] })
      when "prompts/list"
        jsonrpc_result(id, { prompts: [] })
      else
        jsonrpc_error(id, -32601, "Method not found: #{payload['method']}")
      end

    [ response, protocol_version ]
  end

  private

  def negotiate_protocol_version(params)
    requested = params["protocolVersion"].presence ||
                params.dig("_meta", "io.modelcontextprotocol/protocolVersion").presence
    SUPPORTED_PROTOCOL_VERSIONS.include?(requested) ? requested : DEFAULT_PROTOCOL_VERSION
  end

  def server_capabilities
    {
      tools: { listChanged: false },
      resources: { listChanged: false },
      prompts: { listChanged: false }
    }
  end

  def handle_tool_call(id, params)
    tool_name = params["name"].to_s
    args = params["arguments"].is_a?(Hash) ? params["arguments"] : {}

    result =
      case tool_name
      when "create_map" then tool_create_map(args)
      when "get_map" then tool_get_map(args)
      when "update_map" then tool_update_map(args)
      when "add_markers" then tool_add_markers(args)
      when "update_marker" then tool_update_marker(args)
      when "delete_marker" then tool_delete_marker(args)
      when "search_places" then tool_search_places(args)
      else
        return jsonrpc_error(id, -32602, "Unknown tool: #{tool_name}")
      end

    jsonrpc_result(id, result)
  end

  def tool_create_map(args)
    attrs = {
      title: args["title"].to_s.strip,
      description: args["description"].presence&.to_s&.strip,
      slug: args["slug"].presence&.to_s&.strip,
      basemap: args["basemap"].presence&.to_s&.strip || "voyager"
    }
    attrs[:edit_secret] = args["edit_secret"].to_s.strip if args["edit_secret"].present?
    attrs[:creator_email] = args["creator_email"].to_s.strip if args["creator_email"].present?

    map = Map.new(attrs)
    return tool_error(map.errors.full_messages.to_sentence) unless map.save

    creator_email = map.creator_email.to_s.strip
    MapMailer.map_created(map, creator_email).deliver_later if creator_email.present?

    payload = {
      slug: map.slug,
      title: map.title,
      description: map.description.to_s,
      basemap: map.basemap,
      url: map_url_for(map),
      secret_protected: map.secret_protected?,
      email_sent: creator_email.present?
    }

    if args["markers"].is_a?(Array) && args["markers"].any?
      batch = create_markers_for_map(map, args["markers"], near: args["near"])
      return tool_error(batch[:error]) if batch[:error]

      payload[:markers_created] = batch[:created].size
      payload[:markers] = batch[:created]
      payload[:failed_markers] = batch[:failed] if batch[:failed].any?
      payload[:photo_warnings] = batch[:photo_warnings] if batch[:photo_warnings].any?
    end

    tool_success(payload)
  end

  def tool_get_map(args)
    map = find_map(args["slug"])
    return tool_error("Map not found.") unless map

    markers = map.markers.with_rich_text_content.with_attached_photos.map { |m| serialize_marker(map, m) }
    tool_success({
      slug: map.slug,
      title: map.title,
      description: map.description.to_s,
      basemap: map.basemap,
      url: map_url_for(map),
      secret_protected: map.secret_protected?,
      markers_count: markers.size,
      markers: markers
    })
  end

  def tool_update_map(args)
    map = find_map(args["slug"])
    return tool_error("Map not found.") unless map
    return tool_auth_error unless map.authenticate_edit_secret(args["edit_secret"])

    attrs = {}
    attrs[:title] = args["title"].to_s.strip if args.key?("title")
    attrs[:description] = args["description"].to_s.strip if args.key?("description")
    attrs[:basemap] = args["basemap"].to_s.strip if args.key?("basemap")

    return tool_error(map.errors.full_messages.to_sentence) unless map.update(attrs)

    tool_success({
      slug: map.slug,
      title: map.title,
      description: map.description.to_s,
      basemap: map.basemap,
      url: map_url_for(map),
      secret_protected: map.secret_protected?
    })
  end

  def tool_add_markers(args)
    map = find_map(args["slug"])
    return tool_error("Map not found.") unless map
    return tool_auth_error unless map.authenticate_edit_secret(args["edit_secret"])

    raw_markers = args["markers"]
    unless raw_markers.is_a?(Array) && raw_markers.any?
      return tool_error("markers must be a non-empty array.")
    end

    batch = create_markers_for_map(map, raw_markers, near: args["near"])
    return tool_error(batch[:error]) if batch[:error]

    payload = {
      slug: map.slug,
      url: map_url_for(map),
      markers_created: batch[:created].size,
      markers: batch[:created]
    }
    payload[:failed_markers] = batch[:failed] if batch[:failed].any?
    payload[:photo_warnings] = batch[:photo_warnings] if batch[:photo_warnings].any?
    tool_success(payload)
  end

  def tool_update_marker(args)
    map = find_map(args["slug"])
    return tool_error("Map not found.") unless map
    return tool_auth_error unless map.authenticate_edit_secret(args["edit_secret"])

    marker = map.markers.find_by(id: args["marker_id"])
    return tool_error("Marker not found on this map.") unless marker

    attrs = {}
    attrs[:title] = args["title"].to_s.strip if args.key?("title")
    attrs[:address] = args["address"].to_s.strip if args.key?("address")
    attrs[:latitude] = args["latitude"] if args.key?("latitude")
    attrs[:longitude] = args["longitude"] if args.key?("longitude")
    attrs[:color] = args["color"].to_s.strip if args.key?("color")
    attrs[:icon] = args["icon"].to_s.strip if args.key?("icon")
    attrs[:content] = format_notes_html(args["notes"]) if args.key?("notes")

    photo_warnings = []
    if args.key?("photo_urls") || args.key?("photos_base64")
      remote_budget = { remaining: MAX_REMOTE_PHOTOS_PER_CALL }
      photo_result = resolve_marker_photos(args, title: attrs[:title].presence || marker.title, remote_budget: remote_budget, deadline: new_deadline)
      photo_warnings = photo_result[:warnings]
      if attrs.empty? && photo_result[:files].empty? && photo_warnings.any?
        return tool_error(photo_warnings.join("; "))
      end

      attach_marker_photos(marker, photo_result[:files])
    end

    if attrs.any?
      return tool_error(marker.errors.full_messages.to_sentence) unless marker.update(attrs)
    elsif !marker.valid?
      return tool_error(marker.errors.full_messages.to_sentence)
    end

    payload = {
      slug: map.slug,
      url: map_url_for(map),
      marker: serialize_marker(map, marker.reload)
    }
    payload[:photo_warnings] = photo_warnings if photo_warnings.any?
    tool_success(payload)
  end

  def tool_delete_marker(args)
    map = find_map(args["slug"])
    return tool_error("Map not found.") unless map
    return tool_auth_error unless map.authenticate_edit_secret(args["edit_secret"])

    marker = map.markers.find_by(id: args["marker_id"])
    return tool_error("Marker not found on this map.") unless marker

    deleted_id = marker.id
    deleted_title = marker.title
    marker.destroy!

    tool_success({
      slug: map.slug,
      url: map_url_for(map),
      deleted_marker_id: deleted_id,
      deleted_marker_title: deleted_title
    })
  end

  def tool_search_places(args)
    query = args["query"].to_s.strip
    return tool_error("query must be at least 2 characters.") if query.length < 2

    viewport = build_viewport(args["near_latitude"], args["near_longitude"])
    results = @geocoder.search_places(query, viewport: viewport, limit: 6).map do |item|
      {
        name: item[:name],
        address: item[:address],
        latitude: item[:latitude],
        longitude: item[:longitude]
      }
    end

    tool_success({ query: query, results: results })
  end

  def create_markers_for_map(map, raw_markers, near: nil)
    if raw_markers.size > MAX_MARKERS_PER_CALL
      return { error: "Maximum #{MAX_MARKERS_PER_CALL} markers allowed per call." }
    end

    viewport = initial_viewport(map, near)
    deadline = new_deadline
    geocodes_used = 0
    remote_budget = { remaining: MAX_REMOTE_PHOTOS_PER_CALL }
    created = []
    failed = []
    photo_warnings = []

    raw_markers.each_with_index do |item, index|
      unless item.is_a?(Hash)
        failed << { index: index, error: "Marker entry must be an object." }
        next
      end

      title = item["title"].to_s.strip
      if title.blank?
        failed << { index: index, error: "Title is required." }
        next
      end

      address = item["address"].to_s.strip
      lat = parse_coord(item["latitude"])
      lng = parse_coord(item["longitude"])

      if lat.nil? || lng.nil?
        if budget_exceeded?(deadline)
          failed << { index: index, title: title, error: "Request time budget reached before geocoding. Pass latitude and longitude directly or add remaining spots in another call." }
          next
        end

        if geocodes_used >= MAX_GEOCODES_PER_CALL
          failed << { index: index, title: title, error: "Geocode limit (#{MAX_GEOCODES_PER_CALL} per call) exceeded. Provide latitude and longitude." }
          next
        end

        geocodes_used += 1
        found = geocode_spot(title, address, viewport, deadline: deadline)
        unless found
          error_msg =
            if budget_exceeded?(deadline)
              "Request time budget reached while geocoding. Pass latitude and longitude directly or retry this spot."
            else
              "Could not geocode location. Provide latitude and longitude or a more specific address."
            end
          failed << { index: index, title: title, error: error_msg }
          next
        end

        lat = found[:latitude]
        lng = found[:longitude]
        address = found[:address].to_s if address.blank?
      end

      color = item["color"].to_s.strip
      color = "coral" if color.blank?
      icon = item["icon"].to_s.strip
      icon = "pin" if icon.blank?

      marker = map.markers.build(
        title: title,
        address: address.presence,
        latitude: lat,
        longitude: lng,
        color: color,
        icon: icon,
        content: format_notes_html(item["notes"])
      )

      if marker.save
        if item.key?("photo_urls") || item.key?("photos_base64")
          photo_result = resolve_marker_photos(item, title: title, remote_budget: remote_budget, deadline: deadline)
          attach_marker_photos(marker, photo_result[:files])
          photo_warnings.concat(photo_result[:warnings])
        end
        created << serialize_marker(map, marker)
        viewport ||= build_viewport(lat, lng)
      else
        failed << { index: index, title: title, error: marker.errors.full_messages.to_sentence }
      end
    end

    { created: created, failed: failed, photo_warnings: photo_warnings }
  end

  def resolve_marker_photos(item, title:, remote_budget:, deadline: nil)
    files = []
    warnings = []
    fallback_base = title.to_s.parameterize.presence || "photo"

    # Prefer remote URLs first
    Array(item["photo_urls"]).each do |raw_url|
      url = raw_url.to_s.strip
      next if url.blank?

      if files.size >= MAX_PHOTOS_PER_MARKER
        warnings << "#{title}: skipped extra photo (max #{MAX_PHOTOS_PER_MARKER} per marker)"
        break
      end

      if deadline && budget_exceeded?(deadline)
        warnings << "#{title}: skipped remote photo download (request time budget reached)"
        break
      end

      if remote_budget[:remaining] <= 0
        warnings << "#{title}: remote photo limit (#{MAX_REMOTE_PHOTOS_PER_CALL} per call) reached"
        break
      end

      remote_budget[:remaining] -= 1
      loaded = @photo_loader.fetch_url(url)
      if loaded && loaded[:bytes] && loaded[:content_type]
        files << loaded
      else
        warnings << "#{title}: remote photo failed (#{loaded&.dig(:error) || 'unknown error'})"
      end
    end

    # Fallback to base64 photos for remaining slots
    Array(item["photos_base64"]).each_with_index do |entry, idx|
      if files.size >= MAX_PHOTOS_PER_MARKER
        warnings << "#{title}: skipped extra photo (max #{MAX_PHOTOS_PER_MARKER} per marker)"
        break
      end

      decoded = @photo_loader.decode_base64(entry, fallback_name: "#{fallback_base}-#{idx + 1}")
      if decoded && decoded[:bytes] && decoded[:content_type]
        files << decoded
      else
        warnings << "#{title}: base64 photo failed (#{decoded&.dig(:error) || 'unknown error'})"
      end
    end

    { files: files, warnings: warnings }
  end

  def attach_marker_photos(marker, files)
    files.each do |photo|
      marker.photos.attach(
        io: StringIO.new(photo[:bytes]),
        filename: photo[:filename],
        content_type: photo[:content_type]
      )
    end
  end

  def initial_viewport(map, near)
    if near.is_a?(Hash)
      vp = build_viewport(near["latitude"], near["longitude"])
      return vp if vp
    end

    existing_coords = map.markers.pluck(:latitude, :longitude)
    return nil if existing_coords.empty?

    avg_lat = existing_coords.sum { |c| c[0].to_f } / existing_coords.size
    avg_lng = existing_coords.sum { |c| c[1].to_f } / existing_coords.size
    build_viewport(avg_lat, avg_lng)
  end

  def build_viewport(lat, lng)
    lat_f = parse_coord(lat)
    lng_f = parse_coord(lng)
    return nil unless lat_f && lng_f

    { lat: lat_f, lng: lng_f, zoom: 12, bbox: nil }
  end

  def new_deadline
    Process.clock_gettime(Process::CLOCK_MONOTONIC) + @time_budget
  end

  def budget_exceeded?(deadline)
    Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
  end

  def geocode_spot(title, address, viewport, deadline: nil)
    cleaned_address = PlaceGeocoder.strip_unit_number(address)
    queries =
      if cleaned_address.present?
        if PlaceGeocoder.street_address_query?(cleaned_address)
          [ cleaned_address, "#{title}, #{cleaned_address}" ]
        else
          [ "#{title}, #{cleaned_address}", cleaned_address ]
        end
      else
        [ title ]
      end

    queries.uniq.each do |q|
      next if q.length < 2
      return nil if deadline && budget_exceeded?(deadline)

      results = @geocoder.search_places(q, viewport: viewport, limit: 1)
      return results.first if results.any?
    end

    nil
  end

  def parse_coord(val)
    return nil if val.nil? || (val.is_a?(String) && val.strip.empty?)
    return val.to_f if val.is_a?(Numeric)

    Float(val.to_s.strip)
  rescue ArgumentError, TypeError
    nil
  end

  def find_map(raw_slug)
    slug = extract_slug(raw_slug)
    return nil if slug.blank?

    Map.find_by(slug: slug)
  end

  def extract_slug(raw)
    text = raw.to_s.strip
    return "" if text.blank?

    if text.start_with?("http://", "https://")
      path = URI.parse(text).path.to_s
      text = path.split("/").reject(&:blank?).first.to_s
    end

    text.sub(%r{\A/+}, "").sub(%r{/+\z}, "").downcase
  rescue URI::InvalidURIError
    ""
  end

  def format_notes_html(text)
    cleaned = text.to_s.strip
    return "" if cleaned.blank?

    cleaned.split(/\r?\n\s*\r?\n/).filter_map do |paragraph|
      escaped = ERB::Util.html_escape(paragraph.strip).gsub(/\r?\n/, "<br>")
      "<p>#{escaped}</p>" if escaped.present?
    end.join
  end

  def serialize_marker(map, marker)
    {
      id: marker.id,
      title: marker.title,
      address: marker.address.to_s,
      latitude: marker.latitude.to_f,
      longitude: marker.longitude.to_f,
      color: marker.color,
      icon: marker.icon,
      notes: marker.content&.to_plain_text.to_s.strip,
      photos_count: marker.photos.attachments.size,
      url: "#{map_url_for(map)}?spot=#{marker.id}",
      google_maps_url: marker.google_maps_url
    }
  end

  def map_url_for(map)
    "#{@base_url}/#{map.slug}"
  end

  def tool_auth_error
    tool_error("This map is protected by a Map Edit Key. Provide the valid edit_secret to make changes.")
  end

  def tool_success(data)
    {
      content: [ { type: "text", text: JSON.pretty_generate(data) } ],
      isError: false
    }
  end

  def tool_error(message)
    {
      content: [ { type: "text", text: message.to_s } ],
      isError: true
    }
  end

  def jsonrpc_result(id, result)
    { jsonrpc: "2.0", id: id, result: result }
  end

  def jsonrpc_error(id, code, message)
    { jsonrpc: "2.0", id: id, error: { code: code, message: message } }
  end
end
