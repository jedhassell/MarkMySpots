require "bcrypt"

class Map < ApplicationRecord
  BASEMAPS = {
    "voyager" => { label: "Voyager", description: "Clean & colorful" },
    "light" => { label: "Light", description: "Minimal grayscale" },
    "dark" => { label: "Dark", description: "Night contrast" },
    "satellite" => { label: "Satellite", description: "Aerial imagery" },
    "osm" => { label: "Street", description: "OpenStreetMap" }
  }.freeze

  RESERVED_SLUGS = %w[
    maps markers geocode up rails assets active_storage
    new edit admin api m login logout metrics
  ].freeze

  has_many :markers, -> { order(Arel.sql("markers.title COLLATE NOCASE ASC"), :id) }, dependent: :destroy
  has_many :map_views, dependent: :destroy

  attr_reader :edit_secret
  attr_accessor :remove_edit_secret, :creator_email

  generates_token_for :add_edit_key do
    edit_secret_digest
  end

  before_validation :normalize_slug
  before_validation :clear_edit_secret_if_requested

  validates :title, presence: true, length: { maximum: 120 }
  validates :description, length: { maximum: 500 }, allow_blank: true
  validates :slug,
    presence: true,
    uniqueness: { case_sensitive: false, message: "is already taken. Try another name" },
    format: { with: /\A[a-z0-9]+(?:[-_][a-z0-9]+)*\z/, message: "can only contain letters, numbers, hyphens, and underscores" },
    exclusion: { in: RESERVED_SLUGS, message: "is reserved" },
    length: { in: 2..80 }
  validates :basemap, inclusion: { in: BASEMAPS.keys }
  validates :creator_email, format: { with: URI::MailTo::EMAIL_REGEXP, message: "doesn't look like a valid email address" }, allow_blank: true

  def edit_secret=(raw_secret)
    cleaned = raw_secret.to_s.strip
    return if cleaned.blank?

    @edit_secret = cleaned
    self.edit_secret_digest = BCrypt::Password.create(cleaned)
  end

  def secret_protected?
    edit_secret_digest.present?
  end

  def open_for_editing?
    !secret_protected?
  end

  def authenticate_edit_secret(candidate)
    return true if open_for_editing?
    return false if candidate.blank?

    BCrypt::Password.new(edit_secret_digest).is_password?(candidate.to_s.strip)
  rescue BCrypt::Errors::InvalidHash
    false
  end

  def to_param
    slug
  end

  def preview_cache_key
    marker_sig = markers.reorder(:id).pluck(:id, :latitude, :longitude, :color, :updated_at)
    Digest::SHA1.hexdigest([ slug, title, basemap, updated_at.to_i, marker_sig ].to_json)[0, 14]
  end

  private

  def normalize_slug
    if slug.present?
      self.slug = ActiveSupport::Inflector.transliterate(slug.to_s.strip)
        .downcase
        .gsub(/[^a-z0-9\-_]+/, "-")
        .gsub(/-{2,}/, "-")
        .gsub(/\A[-_]+|[-_]+\z/, "")
    elsif title.present? && new_record?
      base = title.to_s.parameterize
      base = "map" if base.length < 2
      candidate = base
      candidate = "#{base}-#{SecureRandom.hex(2)}" while Map.exists?(slug: candidate) || RESERVED_SLUGS.include?(candidate)
      self.slug = candidate
    end
  end

  def clear_edit_secret_if_requested
    if ActiveModel::Type::Boolean.new.cast(remove_edit_secret)
      self.edit_secret_digest = nil
    end
  end
end
