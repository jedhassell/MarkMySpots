# Keep unlocked map sessions persistent across browser restarts (browsers clamp to their max lifetime).
# In production, config.force_ssl automatically marks cookies as Secure.
Rails.application.config.session_store :cookie_store,
  key: "_mark_my_spots_session",
  expire_after: 20.years,
  same_site: :lax,
  httponly: true
