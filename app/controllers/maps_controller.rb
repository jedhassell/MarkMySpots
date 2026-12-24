class MapsController < ApplicationController
  before_action :set_map, only: %i[show preview update unlock lock manage_key update_key]
  rate_limit to: 20, within: 1.minute, only: %i[unlock update_key], with: -> {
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
      creator_email = @map.creator_email.to_s.strip
      if creator_email.present?
        MapMailer.map_created(@map, creator_email).deliver_later
      end

      if @map.secret_protected?
        unlock_map_session!(@map)
        flash[:notice] = if creator_email.present?
          "Map created! We emailed your map link and a private Manage Map Key link."
        else
          "Map created! You're unlocked to edit. Use Share anytime to copy links."
        end
      else
        flash[:notice] = if creator_email.present?
          "Map created! We emailed your map link and a private Manage Map Key link."
        else
          "Map created! Anyone with the link can view and add spots."
        end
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

  def manage_key
    no_store
    return redirect_to_invalid_key_link unless valid_manage_key_token?

    @token = params[:token].to_s
  end

  def update_key
    return redirect_to_invalid_key_link unless valid_manage_key_token?

    secret = params[:edit_secret].to_s.strip
    if secret.present?
      @map.update!(edit_secret: secret)
      unlock_map_session!(@map)
      redirect_to map_path(@map.slug), notice: "Map Edit Key saved! Only people with the key can edit this map now.", status: :see_other
    else
      @map.update!(remove_edit_secret: true)
      lock_map_session!(@map)
      redirect_to map_path(@map.slug), notice: "Map Edit Key cleared! Anyone with the link can edit this map now.", status: :see_other
    end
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
    params.require(:map).permit(:title, :slug, :description, :edit_secret, :basemap, :creator_email)
  end

  def valid_manage_key_token?
    token = params[:token].to_s
    return false if token.blank?

    found = Map.find_by_token_for(:manage_edit_key, token)
    found&.id == @map.id
  end

  def redirect_to_invalid_key_link
    redirect_to map_path(@map.slug), alert: "This Manage Map Key link is invalid."
  end

  def update_map_params
    permitted = %i[title description basemap]
    permitted += %i[edit_secret remove_edit_secret] if @map.secret_protected?
    params.require(:map).permit(*permitted)
  end
end
