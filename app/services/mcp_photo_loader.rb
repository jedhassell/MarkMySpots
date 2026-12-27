# frozen_string_literal: true

require "base64"
require "vips"

module McpPhotoLoader
  extend self

  MIN_PHOTO_BYTES = 64
  MAX_BASE64_BYTES = 5.megabytes
  MAX_IMAGE_DIMENSION = 1600
  REENCODE_THRESHOLD_BYTES = 500.kilobytes
  JPEG_QUALITY = 82
  WEBP_QUALITY = 82

  ALLOWED_EXT_BY_CONTENT_TYPE = {
    "image/jpeg" => "jpg",
    "image/png" => "png",
    "image/webp" => "webp",
    "image/gif" => "gif"
  }.freeze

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

    bytes, ctype = optimize_for_web(bytes, ctype)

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

  def optimize_for_web(bytes, content_type)
    return [ bytes, content_type ] if content_type == "image/gif"

    image = Vips::Image.new_from_buffer(bytes, "")
    needs_resize = image.width > MAX_IMAGE_DIMENSION || image.height > MAX_IMAGE_DIMENSION
    needs_compress = bytes.bytesize > REENCODE_THRESHOLD_BYTES
    return [ bytes, content_type ] unless needs_resize || needs_compress

    image = image.autorot
    if image.width > MAX_IMAGE_DIMENSION || image.height > MAX_IMAGE_DIMENSION
      needs_resize = true
      scale = MAX_IMAGE_DIMENSION.to_f / [ image.width, image.height ].max
      image = image.resize(scale)
    end

    if content_type == "image/webp" || (content_type == "image/png" && image.has_alpha?)
      optimized = image.write_to_buffer(".webp", Q: WEBP_QUALITY, strip: true).b
      new_type = "image/webp"
    else
      optimized = image.write_to_buffer(".jpg", Q: JPEG_QUALITY, strip: true).b
      new_type = "image/jpeg"
    end

    return [ bytes, content_type ] if !needs_resize && optimized.bytesize >= bytes.bytesize

    [ optimized, new_type ]
  rescue Vips::Error, StandardError => e
    Rails.logger.warn("MCP photo optimization skipped: #{e.message}")
    [ bytes, content_type ]
  end
end
