class SitemapsController < ApplicationController
  def show
    expires_in 1.hour, public: true
    @maps = Map.where(in_sitemap: true).joins(:markers).distinct.order(views_count: :desc, updated_at: :desc)
  end
end
