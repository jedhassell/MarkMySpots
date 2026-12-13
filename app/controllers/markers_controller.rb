class MarkersController < ApplicationController
  before_action :set_map
  before_action :set_marker, only: %i[show edit update destroy move]
  before_action :require_edit_access!, except: %i[show]

  def show
    @can_edit = unlocked_map?(@map)
  end

  def new
    @marker = @map.markers.build(
      latitude: params[:latitude],
      longitude: params[:longitude],
      title: params[:title],
      address: params[:address],
      color: params[:color].presence || "coral",
      icon: params[:icon].presence || "pin"
    )
  end

  def create
    @marker = @map.markers.build(marker_params)

    if @marker.save
      @can_edit = true
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to map_path(@map.slug), notice: "Spot added!" }
      end
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
  end

  def update
    attrs = marker_params
    new_photos = attrs.delete(:photos)&.reject(&:blank?)
    @marker.assign_attributes(attrs)
    @marker.photos.attach(new_photos) if new_photos.present?

    if @marker.save
      purge_selected_photos if params[:remove_photo_ids].present?
      @can_edit = true

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to map_path(@map.slug), notice: "Spot updated!", status: :see_other }
      end
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @marker_id = @marker.id
    @marker.destroy!

    respond_to do |format|
      format.turbo_stream
      format.html { redirect_to map_path(@map.slug), notice: "Spot deleted.", status: :see_other }
    end
  end

  def move
    if @marker.update(latitude: params[:latitude], longitude: params[:longitude])
      render json: { ok: true, marker: @marker.to_map_json }
    else
      render json: { ok: false, errors: @marker.errors.full_messages }, status: :unprocessable_entity
    end
  end

  private

  def set_map
    @map = Map.find_by!(slug: params[:map_slug].to_s.downcase)
  end

  def set_marker
    @marker = @map.markers.find(params[:id])
  end

  def require_edit_access!
    return if unlocked_map?(@map)

    respond_to do |format|
      format.json { render json: { error: "Map key required" }, status: :forbidden }
      format.turbo_stream { head :forbidden }
      format.html { redirect_to map_path(@map.slug), alert: "Unlock this map with the map key to make changes." }
    end
  end

  def marker_params
    params.require(:marker).permit(
      :title, :address, :latitude, :longitude, :color, :icon, :content, photos: []
    )
  end

  def purge_selected_photos
    ids = Array(params[:remove_photo_ids]).map(&:to_i)
    @marker.photos.attachments.where(id: ids).find_each(&:purge)
  end
end
