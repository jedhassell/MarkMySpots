require "digest"

class ApplicationController < ActionController::Base
  helper_method :unlocked_map?

  private

  def unlocked_map?(map)
    return false if map.nil?
    return true if map.open_for_editing?

    stored = session[:unlocked_maps]
    return false unless stored.is_a?(Hash)

    expected = secret_fingerprint(map)
    actual = stored[map.slug].to_s
    return false if actual.blank? || expected.blank?

    ActiveSupport::SecurityUtils.secure_compare(actual, expected)
  end

  def unlock_map_session!(map)
    return if map.open_for_editing?

    session[:unlocked_maps] = (session[:unlocked_maps] || {}).merge(
      map.slug => secret_fingerprint(map)
    )
  end

  def lock_map_session!(map)
    return unless session[:unlocked_maps].is_a?(Hash)

    session[:unlocked_maps] = session[:unlocked_maps].except(map.slug)
  end

  def secret_fingerprint(map)
    Digest::SHA256.hexdigest(map.edit_secret_digest.to_s)
  end
end
