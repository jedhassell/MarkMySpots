class Marker < ApplicationRecord
  COLORS = {
    "coral" => { name: "Coral", hex: "#F43F5E", bg: "#FFE4E6", text: "#BE123C" },
    "indigo" => { name: "Indigo", hex: "#4F46E5", bg: "#E0E7FF", text: "#3730A3" },
    "emerald" => { name: "Emerald", hex: "#10B981", bg: "#D1FAE5", text: "#047857" },
    "amber" => { name: "Amber", hex: "#F59E0B", bg: "#FEF3C7", text: "#B45309" },
    "sky" => { name: "Sky", hex: "#0EA5E9", bg: "#E0F2FE", text: "#0369A1" },
    "violet" => { name: "Violet", hex: "#8B5CF6", bg: "#EDE9FE", text: "#6D28D9" },
    "teal" => { name: "Teal", hex: "#14B8A6", bg: "#CCFBF1", text: "#0F766E" },
    "slate" => { name: "Slate", hex: "#334155", bg: "#F1F5F9", text: "#1E293B" }
  }.freeze

  ICONS = {
    "pin" => { name: "Spot", emoji: "📍" },
    "utensils" => { name: "Food", emoji: "🍽️" },
    "coffee" => { name: "Cafe", emoji: "☕" },
    "camera" => { name: "Viewpoint", emoji: "📸" },
    "bed" => { name: "Stay", emoji: "🛏️" },
    "tree" => { name: "Nature", emoji: "🌲" },
    "star" => { name: "Favorite", emoji: "⭐" },
    "bag" => { name: "Shop", emoji: "🛍️" }
  }.freeze

  ALLOWED_PHOTO_TYPES = %w[image/png image/jpeg image/webp image/gif].freeze
  MAX_PHOTO_SIZE = 15.megabytes
  STREET_ADDRESS_PATTERN = /\b(?:st|street|ave|avenue|rd|road|blvd|boulevard|dr|drive|ln|lane|ct|court|pl|place|way|hwy|highway|pkwy|parkway|cir|circle|ter|terrace|trl|trail|sq|square|pier|alley|row|walk|plaza|broadway|rue|via|calle|strasse|straße)\b|&/i

  belongs_to :map, touch: true
  has_rich_text :content
  has_many_attached :photos

  validates :title, presence: true, length: { maximum: 150 }
  validates :address, length: { maximum: 255 }, allow_blank: true
  validates :latitude, presence: true, numericality: { greater_than_or_equal_to: -90, less_than_or_equal_to: 90 }
  validates :longitude, presence: true, numericality: { greater_than_or_equal_to: -180, less_than_or_equal_to: 180 }
  validates :color, inclusion: { in: COLORS.keys }
  validates :icon, inclusion: { in: ICONS.keys }
  validate :acceptable_photos

  def color_meta
    COLORS[color] || COLORS["coral"]
  end

  def icon_meta
    ICONS[icon] || ICONS["pin"]
  end

  def plain_excerpt(limit: 110)
    text = content&.to_plain_text.to_s.gsub(/\s+/, " ").strip
    return "" if text.blank?

    text.truncate(limit)
  end

  def google_maps_url
    query =
      if specific_address?
        if title.present? && !address.downcase.start_with?(title.downcase)
          "#{title}, #{address}"
        else
          address
        end
      else
        "#{latitude},#{longitude}"
      end

    "https://www.google.com/maps/search/?#{URI.encode_www_form(api: 1, query: query)}"
  end

  def to_map_json(routes = Rails.application.routes.url_helpers)
    {
      id: id,
      title: title,
      address: address.to_s,
      latitude: latitude.to_f,
      longitude: longitude.to_f,
      color: color,
      color_hex: color_meta[:hex],
      icon: icon,
      icon_name: icon_meta[:name],
      excerpt: plain_excerpt,
      photos_count: photos.attachments.size,
      show_url: routes.map_marker_path(map.slug, id),
      move_url: routes.move_map_marker_path(map.slug, id)
    }
  end

  private

  def specific_address?
    parts = address.to_s.split(",").map(&:strip).reject(&:blank?)
    return false if parts.size < 2

    first = parts.first
    first.match?(/\d/) || first.match?(STREET_ADDRESS_PATTERN)
  end

  def acceptable_photos
    return unless photos.attached?

    photos.each do |photo|
      unless ALLOWED_PHOTO_TYPES.include?(photo.blob.content_type)
        errors.add(:photos, "must be PNG, JPEG, WebP, or GIF images")
      end

      if photo.blob.byte_size > MAX_PHOTO_SIZE
        errors.add(:photos, "must each be smaller than 15 MB")
      end
    end
  end
end
