// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"
import "controllers"

import "trix"
import "@rails/actiontext"

// Restrict inline Trix attachments to images up to 15 MB
document.addEventListener("trix-file-accept", (event) => {
  const allowed = ["image/png", "image/jpeg", "image/webp", "image/gif"]
  const maxBytes = 15 * 1024 * 1024

  if (!allowed.includes(event.file.type)) {
    event.preventDefault()
    alert("Only PNG, JPEG, WebP, and GIF images can be embedded inside notes.")
  } else if (event.file.size > maxBytes) {
    event.preventDefault()
    alert("Images must be smaller than 15 MB.")
  }
})
