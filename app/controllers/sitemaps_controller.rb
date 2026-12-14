class SitemapsController < ApplicationController
  def show
    expires_in 1.hour, public: true
    @maps = Map.joins(:markers).distinct.order(views_count: :desc, updated_at: :desc)
  end
end
