import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["item"]

  connect() {
    this.timers = this.itemTargets.map((el) => {
      const delay = el.dataset.toastKind === "alert" ? 9000 : 4500
      return setTimeout(() => this.fadeOut(el), delay)
    })
  }

  disconnect() {
    (this.timers || []).forEach((t) => clearTimeout(t))
  }

  dismiss(event) {
    const item = event.currentTarget.closest('[data-toast-target="item"]')
    if (item) this.fadeOut(item)
  }

  fadeOut(el) {
    if (!el.isConnected) return
    el.classList.add("opacity-0", "-translate-y-2")
    setTimeout(() => el.remove(), 250)
  }
}
