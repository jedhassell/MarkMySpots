# Persist unlocked map sessions across browser restarts for 30 days.
# In production, config.force_ssl automatically marks cookies as Secure.
Rails.application.config.session_store :cookie_store,
  key: "_mark_my_spots_session",
  expire_after: 30.days,
  same_site: :lax,
  httponly: true
