class SitemapsController < ApplicationController
  def show
    no_store
    @maps = Map.where(in_sitemap: true).joins(:markers).distinct.order(views_count: :desc, updated_at: :desc)
  end
end
