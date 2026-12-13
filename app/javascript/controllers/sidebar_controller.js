import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["drawer", "filterInput", "card"]

  connect() {
    // Map-first: start collapsed so the full-bleed map is immediately the hero
    this.open = false
    this.drawerTarget.classList.add("-translate-x-[120%]")
  }

  toggle() {
    this.open = !this.open
    this.drawerTarget.classList.toggle("-translate-x-[120%]", !this.open)
  }

  closeOnMobile() {
    if (window.innerWidth < 768 && this.open) {
      this.open = false
      this.drawerTarget.classList.add("-translate-x-[120%]")
    }
  }

  filter() {
    const q = this.filterInputTarget.value.trim().toLowerCase()
    this.cardTargets.forEach((card) => {
      const hay = card.dataset.searchText || ""
      card.classList.toggle("hidden", q.length > 0 && !hay.includes(q))
    })
  }
}
