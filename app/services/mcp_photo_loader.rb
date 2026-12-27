# frozen_string_literal: true

require "base64"
require "ipaddr"
require "net/http"
require "resolv"
require "uri"

module McpPhotoLoader
  extend self

  class TooLargeError < StandardError; end

  MIN_PHOTO_BYTES = 64
  MAX_REMOTE_BYTES = 10.megabytes
  MAX_BASE64_BYTES = 5.megabytes
  MAX_REDIRECTS = 3
  ALLOWED_PORTS = [ 80, 443 ].freeze
  USER_AGENT = "MarkMySpots/2.0 (MCP Photo Fetcher)"

  ALLOWED_EXT_BY_CONTENT_TYPE = {
    "image/jpeg" => "jpg",
    "image/png" => "png",
    "image/webp" => "webp",
    "image/gif" => "gif"
  }.freeze

  BLOCKED_IP_RANGES = [
    "0.0.0.0/8",
    "10.0.0.0/8",
    "100.64.0.0/10",
    "127.0.0.0/8",
    "169.254.0.0/16",
    "172.16.0.0/12",
    "192.0.0.0/24",
    "192.168.0.0/16",
    "198.18.0.0/15",
    "224.0.0.0/4",
    "240.0.0.0/4",
    "::/128",
    "::1/128",
    "fc00::/7",
    "fe80::/10",
    "ff00::/8"
  ].map { |cidr| IPAddr.new(cidr) }.freeze

  def public_ip?(ip_str)
    addr = IPAddr.new(ip_str.to_s.strip)
    addr = addr.native if addr.ipv4_mapped?
    BLOCKED_IP_RANGES.none? { |range| range.include?(addr) }
  rescue IPAddr::InvalidAddressError
    false
  end

  def resolve_public_ip(host)
    cleaned = host.to_s.strip.delete_prefix("[").delete_suffix("]")
    return nil if cleaned.blank?

    if literal_ip?(cleaned)
      return public_ip?(cleaned) ? cleaned : nil
    end

    addresses = Resolv.getaddresses(cleaned)
    return nil if addresses.empty?
    return nil unless addresses.all? { |addr| public_ip?(addr) }

    addresses.first
  rescue Resolv::ResolvError, StandardError
    nil
  end

  def fetch_url(raw_url, redirects_left: MAX_REDIRECTS)
    clean_url = raw_url.to_s.split("#", 2).first.to_s.strip
    uri = URI.parse(clean_url)
    return { error: "Only http/https image URLs are allowed" } unless uri.is_a?(URI::HTTP) || uri.is_a?(URI::HTTPS)
    return { error: "Image URL must not include credentials" } if uri.user.present? || uri.password.present?
    return { error: "Image URL host is missing" } if uri.host.blank?
    return { error: "Only ports 80 and 443 are allowed" } unless ALLOWED_PORTS.include?(uri.port)

    resolved_ip = resolve_public_ip(uri.host)
    return { error: "Blocked or unresolvable host" } unless resolved_ip

    http = Net::HTTP.new(uri.host, uri.port)
    http.ipaddr = resolved_ip
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = 4
    http.read_timeout = 8

    req = Net::HTTP::Get.new(uri.request_uri)
    req["User-Agent"] = USER_AGENT
    req["Accept"] = "image/jpeg,image/png,image/webp,image/gif,*/*;q=0.8"

    redirect_target = nil
    error = nil
    bytes = String.new(encoding: Encoding::BINARY)

    http.request(req) do |res|
      case res
      when Net::HTTPRedirection
        if redirects_left <= 0 || res["location"].blank?
          error = "Too many redirects"
        else
          redirect_target = URI.join(uri, res["location"]).to_s
        end
      when Net::HTTPSuccess
        content_length = res["content-length"].to_i if res["content-length"].present?
        if content_length && content_length > MAX_REMOTE_BYTES
          error = "Image exceeds #{MAX_REMOTE_BYTES / 1.megabyte} MB limit"
        else
          res.read_body do |chunk|
            bytes << chunk.b
            raise TooLargeError if bytes.bytesize > MAX_REMOTE_BYTES
          end
        end
      else
        error = "HTTP #{res.code}"
      end
    end

    return fetch_url(redirect_target, redirects_left: redirects_left - 1) if redirect_target
    return { error: error } if error

    ctype = detect_image_type(bytes)
    return { error: "Unsupported image format or invalid size" } unless ctype

    raw_name = File.basename(uri.path.to_s)
    {
      bytes: bytes,
      content_type: ctype,
      filename: safe_filename(raw_name.presence || "photo", ctype)
    }
  rescue TooLargeError
    { error: "Image exceeds #{MAX_REMOTE_BYTES / 1.megabyte} MB limit" }
  rescue URI::InvalidURIError
    { error: "Invalid image URL" }
  rescue StandardError => e
    { error: e.message }
  end

  def decode_base64(entry, fallback_name: "photo")
    return { error: "Base64 photo entry must be an object" } unless entry.is_a?(Hash)

    raw_data = (entry["data"] || entry["data_base64"]).to_s.strip
    return { error: "Base64 photo data is blank" } if raw_data.blank?

    cleaned = raw_data.sub(/\Adata:image\/[a-z0-9.+-]+;base64,/i, "").gsub(/\s+/, "")
    max_encoded = (MAX_BASE64_BYTES * 4 / 3) + 128
    return { error: "Base64 image exceeds #{MAX_BASE64_BYTES / 1.megabyte} MB limit" } if cleaned.bytesize > max_encoded

    bytes = Base64.strict_decode64(cleaned).b
    return { error: "Base64 image exceeds #{MAX_BASE64_BYTES / 1.megabyte} MB limit" } if bytes.bytesize > MAX_BASE64_BYTES

    ctype = detect_image_type(bytes)
    return { error: "Unsupported image format or invalid size" } unless ctype

    {
      bytes: bytes,
      content_type: ctype,
      filename: safe_filename(entry["filename"].presence || fallback_name, ctype)
    }
  rescue ArgumentError
    { error: "Invalid base64 image data" }
  end

  def detect_image_type(bytes)
    return nil if bytes.nil? || bytes.bytesize < MIN_PHOTO_BYTES || bytes.bytesize > Marker::MAX_PHOTO_SIZE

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

  private

  def literal_ip?(host)
    IPAddr.new(host)
    true
  rescue IPAddr::InvalidAddressError
    false
  end
end
