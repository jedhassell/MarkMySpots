# Prevent libvips thread-pool and operation-cache lock contention in Puma
# (e.g. during ActiveStorage variant generation).
ENV["VIPS_CONCURRENCY"] ||= "1"

Rails.application.config.after_initialize do
  require "vips"
  Vips.concurrency_set(1) if Vips.respond_to?(:concurrency_set)
  Vips.cache_set_max(0) if Vips.respond_to?(:cache_set_max)
rescue StandardError => e
  Rails.logger.warn("libvips initializer skipped: #{e.class}: #{e.message}")
end
