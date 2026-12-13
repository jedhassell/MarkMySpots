import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["overlay", "image", "prevBtn", "nextBtn"]

  connect() {
    this.urls = []
    this.index = 0
  }

  open(event) {
    const urls = event.params.urls || []
    const index = Number(event.params.index || 0)
    if (urls.length === 0) return

    this.urls = urls
    this.index = index
    this.render()
    this.overlayTarget.classList.remove("hidden")
  }

  openFromRichText(event) {
    const img = event.target.closest("img")
    if (!img) return

    event.preventDefault()
    const src = img.closest("a")?.href || img.src
    if (!src) return

    this.urls = [src]
    this.index = 0
    this.render()
    this.overlayTarget.classList.remove("hidden")
  }

  render() {
    this.imageTarget.src = this.urls[this.index] || ""
    const multi = this.urls.length > 1
    this.prevBtnTarget.classList.toggle("hidden", !multi)
    this.nextBtnTarget.classList.toggle("hidden", !multi)
  }

  prev(event) {
    if (this.overlayTarget.classList.contains("hidden")) return
    event?.stopPropagation()
    if (this.urls.length <= 1) return
    this.index = (this.index - 1 + this.urls.length) % this.urls.length
    this.render()
  }

  next(event) {
    if (this.overlayTarget.classList.contains("hidden")) return
    event?.stopPropagation()
    if (this.urls.length <= 1) return
    this.index = (this.index + 1) % this.urls.length
    this.render()
  }

  backdropClose(event) {
    if (event.target === this.overlayTarget) {
      this.close()
    }
  }

  close() {
    this.overlayTarget.classList.add("hidden")
    this.imageTarget.src = ""
  }
}
