Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  root "maps#index"
  get "/sitemap.xml", to: "sitemaps#show", as: :sitemap, defaults: { format: :xml }

  resources :maps, only: %i[create]

  get "/geocode/search", to: "geocodes#search", as: :geocode_search
  get "/geocode/reverse", to: "geocodes#reverse", as: :geocode_reverse

  match "/mcp", to: "mcp#handle", via: %i[post get delete options], as: :mcp
  get "/docs", to: "docs#show", as: :docs
  get "/.well-known/agent-skills/index.json", to: "agent_skills#index", format: false, as: :agent_skills_index
  get "/.well-known/agent-skills/:name/SKILL.md", to: "agent_skills#show", format: false, as: :agent_skill

  get "/metrics", to: "metrics#show", as: :metrics
  post "/metrics/login", to: "metrics#login", as: :metrics_login
  delete "/metrics/logout", to: "metrics#logout", as: :metrics_logout
  patch "/metrics/maps/:id/sitemap", to: "metrics#toggle_sitemap", as: :metrics_toggle_sitemap

  # Redirect any previously shared /m/:slug links cleanly to /:slug
  get "/m/:slug", to: "maps#legacy_redirect"

  slug_constraint = lambda do |req|
    val = (req.path_parameters[:slug] || req.path_parameters[:map_slug]).to_s.downcase
    val.match?(/\A[a-z0-9][a-z0-9\-_]*\z/) && !Map::RESERVED_SLUGS.include?(val)
  end

  scope "/:map_slug", as: :map, constraints: slug_constraint do
    resources :markers, only: %i[show new create edit update destroy] do
      member do
        patch :move
      end
    end
  end

  get "/:slug/preview.jpg", to: "maps#preview", as: :map_preview, constraints: slug_constraint
  get "/:slug/manage-key", to: "maps#manage_key", as: :manage_map_key, constraints: slug_constraint
  post "/:slug/manage-key", to: "maps#update_key", constraints: slug_constraint
  post "/:slug/unlock", to: "maps#unlock", as: :unlock_map, constraints: slug_constraint
  delete "/:slug/unlock", to: "maps#lock", as: :lock_map, constraints: slug_constraint
  patch "/:slug", to: "maps#update", constraints: slug_constraint
  get "/:slug", to: "maps#show", as: :map, constraints: slug_constraint, format: false
end
