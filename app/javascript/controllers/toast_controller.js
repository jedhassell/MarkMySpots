import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["item"]

  connect() {
    this.timer = setTimeout(() => {
      this.itemTargets.forEach((el) => this.fadeOut(el))
    }, 4500)
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  dismiss(event) {
    const item = event.currentTarget.closest('[data-toast-target="item"]')
    if (item) this.fadeOut(item)
  }

  fadeOut(el) {
    el.classList.add("opacity-0", "translate-x-4")
    setTimeout(() => el.remove(), 250)
  }
}
