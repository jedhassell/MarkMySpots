require "bcrypt"

class MetricsController < ApplicationController
  before_action :no_store
  rate_limit to: 10, within: 1.minute, only: :login, with: -> {
    redirect_to metrics_path, alert: "Too many login attempts. Please wait a minute and try again.", status: :see_other
  }

  def show
    unless metrics_authenticated?
      return render :login
    end

    now = Time.current
    @total_maps = Map.count
    @total_markers = Marker.count
    @total_views = Map.sum(:views_count)

    @new_maps_24h = Map.where(created_at: 24.hours.ago..now).count
    @new_maps_7d = Map.where(created_at: 7.days.ago..now).count
    @new_maps_30d = Map.where(created_at: 30.days.ago..now).count

    @new_markers_24h = Marker.where(created_at: 24.hours.ago..now).count
    @new_markers_7d = Marker.where(created_at: 7.days.ago..now).count
    @new_markers_30d = Marker.where(created_at: 30.days.ago..now).count

    @views_24h = MapView.where(created_at: 24.hours.ago..now).count
    @views_7d = MapView.where(created_at: 7.days.ago..now).count
    @views_30d = MapView.where(created_at: 30.days.ago..now).count

    @daily_stats = build_daily_stats(days: 14)
    @max_daily_views = [ @daily_stats.map { |d| d[:views] }.max.to_i, 1 ].max

    marker_counts = Marker.group(:map_id).count
    views_1d_by_map = MapView.where(created_at: 24.hours.ago..now).group(:map_id).count
    views_7d_by_map = MapView.where(created_at: 7.days.ago..now).group(:map_id).count

    @sort = %w[views views_1d views_7d recent].include?(params[:sort]) ? params[:sort] : "views"
    maps_scope = if @sort == "recent"
      Map.order(created_at: :desc, id: :desc)
    else
      Map.order(views_count: :desc, created_at: :desc)
    end

    @maps = maps_scope.map do |map|
      {
        map: map,
        markers_count: marker_counts[map.id] || 0,
        views_1d: views_1d_by_map[map.id] || 0,
        views_7d: views_7d_by_map[map.id] || 0
      }
    end

    if @sort == "views_1d"
      @maps.sort_by! { |entry| [ -entry[:views_1d], -entry[:views_7d], -entry[:map].views_count, -entry[:map].created_at.to_i ] }
    elsif @sort == "views_7d"
      @maps.sort_by! { |entry| [ -entry[:views_7d], -entry[:map].views_count, -entry[:map].created_at.to_i ] }
    end

    @recent_maps = Map.order(created_at: :desc).limit(12)
    @recent_markers = Marker.includes(:map).with_attached_photos.order(created_at: :desc, id: :desc).limit(100)
  end

  def login
    if valid_metrics_password?(params[:password])
      session[:metrics_auth] = session_token
      redirect_to metrics_path, notice: "Welcome to Metrics.", status: :see_other
    else
      redirect_to metrics_path, alert: "Invalid metrics password.", status: :see_other
    end
  end

  def logout
    session.delete(:metrics_auth)
    redirect_to metrics_path, notice: "Signed out of Metrics.", status: :see_other
  end

  def toggle_sitemap
    return head :forbidden unless metrics_authenticated?

    @map = Map.find_by!(slug: params[:id].to_s.downcase)
    @map.update!(in_sitemap: !@map.in_sitemap?)

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: turbo_stream.replace(
          view_context.dom_id(@map, :sitemap_toggle),
          partial: "metrics/sitemap_toggle",
          locals: { map: @map, sort: params[:sort] }
        )
      end
      format.html { redirect_to metrics_path(sort: params[:sort].presence), status: :see_other }
    end
  end

  private

  def password_hash
    ENV["METRICS_PASSWORD_HASH"].presence || Rails.application.credentials.metrics_password_hash.to_s
  end

  def session_token
    Digest::SHA256.hexdigest("metrics:#{password_hash}")
  end

  def metrics_authenticated?
    stored = session[:metrics_auth].to_s
    return false if stored.blank? || password_hash.blank?

    ActiveSupport::SecurityUtils.secure_compare(stored, session_token)
  end

  def valid_metrics_password?(candidate)
    return false if candidate.blank? || password_hash.blank?

    BCrypt::Password.new(password_hash).is_password?(candidate.to_s)
  rescue BCrypt::Errors::InvalidHash
    false
  end

  def build_daily_stats(days:)
    start_date = (days - 1).days.ago.to_date
    range = start_date.beginning_of_day..Time.current

    maps_by_day = Map.where(created_at: range).pluck(:created_at).each_with_object(Hash.new(0)) { |t, h| h[t.to_date] += 1 }
    markers_by_day = Marker.where(created_at: range).pluck(:created_at).each_with_object(Hash.new(0)) { |t, h| h[t.to_date] += 1 }
    views_by_day = MapView.where(created_at: range).pluck(:created_at).each_with_object(Hash.new(0)) { |t, h| h[t.to_date] += 1 }

    (start_date..Date.current).to_a.reverse.map do |date|
      {
        date: date,
        maps: maps_by_day[date],
        markers: markers_by_day[date],
        views: views_by_day[date]
      }
    end
  end
end
