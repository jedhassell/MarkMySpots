class MapsController < ApplicationController
  before_action :set_map, only: %i[show preview update unlock lock]
  rate_limit to: 20, within: 1.minute, only: :unlock, with: -> {
    redirect_to map_path(params[:slug]), alert: "Too many unlock attempts. Please wait a minute and try again.", status: :see_other
  }

  def index
    no_store
    @map = Map.new
    @example_map = Map.find_by(slug: "example")
    @total_maps = Map.count
    @total_markers = Marker.count
  end

  def create
    @map = Map.new(create_map_params)

    if @map.save
      if @map.secret_protected?
        unlock_map_session!(@map)
        flash[:notice] = "Map created! You're unlocked to edit. Use Share anytime to copy links."
      else
        flash[:notice] = "Map created! Anyone with the link can view and add spots."
      end

      redirect_to map_path(@map.slug)
    else
      @example_map = Map.find_by(slug: "example")
      @total_maps = Map.count
      @total_markers = Marker.count
      render :index, status: :unprocessable_entity
    end
  end

  def show
    no_store
    if params[:secret].present?
      if @map.authenticate_edit_secret(params[:secret])
        unlock_map_session!(@map)
        flash[:notice] = "Edit mode unlocked! You can add, edit, and organize spots."
      else
        flash[:alert] = "That edit link key wasn't valid. Opened in read-only mode."
      end
      return redirect_to map_path(@map.slug, spot: params[:spot].presence)
    end

    @map.map_views.create(ip_address: request.headers["CF-Connecting-IP"].presence || request.remote_ip)
    @markers = @map.markers.with_rich_text_content.with_attached_photos
    @can_edit = unlocked_map?(@map)
  end

  def preview
    etag = @map.preview_cache_key
    expires_in 1.year, public: true, immutable: true
    return unless stale?(etag: etag, public: true)

    jpeg_bytes = MapPreviewRenderer.render_or_cached(@map)
    send_data jpeg_bytes, type: "image/jpeg", disposition: "inline"
  end

  def update
    unless unlocked_map?(@map)
      return redirect_to map_path(@map.slug), alert: "Unlock this map first to change settings."
    end

    if @map.update(update_map_params)
      unlock_map_session!(@map) if @map.secret_protected?
      redirect_to map_path(@map.slug), notice: "Map settings updated.", status: :see_other
    else
      redirect_to map_path(@map.slug), alert: @map.errors.full_messages.to_sentence, status: :see_other
    end
  end

  def unlock
    if @map.authenticate_edit_secret(params[:edit_secret])
      unlock_map_session!(@map)
      redirect_to map_path(@map.slug), notice: "Edit mode unlocked!", status: :see_other
    else
      redirect_to map_path(@map.slug), alert: "Incorrect map key. Double-check and try again.", status: :see_other
    end
  end

  def lock
    lock_map_session!(@map)
    redirect_to map_path(@map.slug), notice: "Switched to read-only preview mode.", status: :see_other
  end

  def legacy_redirect
    slug = params[:slug].to_s.parameterize
    if Map.exists?(slug: slug)
      redirect_to map_path(slug, secret: params[:secret].presence), status: :moved_permanently
    else
      redirect_to root_path, alert: "No map found for '#{params[:slug]}'."
    end
  end

  private

  def set_map
    @map = Map.find_by!(slug: params[:slug].to_s.downcase)
  rescue ActiveRecord::RecordNotFound
    redirect_to root_path, alert: "No map found for '#{params[:slug]}'."
  end

  def create_map_params
    params.require(:map).permit(:title, :slug, :description, :edit_secret, :basemap)
  end

  def update_map_params
    permitted = %i[title description basemap]
    permitted += %i[edit_secret remove_edit_secret] if @map.secret_protected?
    params.require(:map).permit(*permitted)
  end
end
