import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["container", "input", "results", "clearBtn"]
  static values = { url: String }

  connect() {
    this.timer = null
    this.abortController = null
    this.items = []
    this.viewport = null
  }

  disconnect() {
    clearTimeout(this.timer)
    if (this.abortController) {
      this.abortController.abort()
      this.abortController = null
    }
  }

  updateViewport(event) {
    this.viewport = event.detail
  }

  handleOutsideClick(event) {
    if (this.hasContainerTarget && !this.containerTarget.contains(event.target)) {
      this.hideResults()
    }
  }

  query() {
    const q = this.inputTarget.value.trim()
    this.clearBtnTarget.classList.toggle("hidden", q.length === 0)

    clearTimeout(this.timer)
    if (q.length < 2) {
      this.hideResults()
      return
    }

    this.timer = setTimeout(() => this.performSearch(q), 260)
  }

  async performSearch(q) {
    if (this.abortController) this.abortController.abort()
    const controller = new AbortController()
    this.abortController = controller

    try {
      const params = new URLSearchParams({ q })
      if (this.viewport) {
        params.set("lat", this.viewport.lat)
        params.set("lng", this.viewport.lng)
        params.set("zoom", this.viewport.zoom)
        if (this.viewport.bbox) params.set("bbox", this.viewport.bbox)
      }

      const res = await fetch(`${this.urlValue}?${params.toString()}`, {
        headers: { Accept: "application/json" },
        signal: controller.signal
      })
      if (!res.ok) return

      this.items = await res.json()
      this.renderResults()
    } catch (err) {
      if (err.name === "AbortError") return
      this.hideResults()
    }
  }

  renderResults() {
    if (this.items.length === 0) {
      this.resultsTarget.innerHTML = `<div class="px-4 py-3 text-xs text-[#6B6456]">No places found. Try a city, address, or landmark.</div>`
      this.resultsTarget.classList.remove("hidden")
      return
    }

    this.resultsTarget.innerHTML = this.items.map((item, idx) => `
      <button type="button"
              data-action="search#select"
              data-index="${idx}"
              class="w-full text-left px-4 py-2.5 hover:bg-[#F4EDE0] transition flex items-start gap-2.5 cursor-pointer">
        <svg class="w-4 h-4 text-[#C2412D] shrink-0 mt-0.5" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
          <path stroke-linecap="round" stroke-linejoin="round" d="M12 2C7.58 2 4 5.58 4 10c0 5.25 8 12 8 12s8-6.75 8-12c0-4.42-3.58-8-8-8z"/>
          <circle cx="12" cy="10" r="2.5"/>
        </svg>
        <div class="min-w-0 flex-1">
          <div class="flex items-center justify-between gap-2">
            <p class="text-sm font-semibold text-[#151A1E] truncate">${this.escapeHtml(item.name)}</p>
            ${item.in_view ? `<span class="shrink-0 text-[10px] font-semibold uppercase tracking-wide px-1.5 py-0.5 rounded bg-emerald-50 text-emerald-700 ring-1 ring-emerald-200/70">In view</span>` : ""}
          </div>
          ${item.address ? `<p class="text-xs text-[#6B6456] truncate">${this.escapeHtml(item.address)}</p>` : ""}
        </div>
      </button>
    `).join("")

    this.resultsTarget.classList.remove("hidden")
  }

  select(event) {
    const idx = Number(event.currentTarget.dataset.index)
    const item = this.items[idx]
    if (!item) return

    this.inputTarget.value = item.name
    this.hideResults()
    this.dispatch("selected", { detail: item })
  }

  showResults() {
    if (this.items.length > 0 && this.inputTarget.value.trim().length >= 2) {
      this.resultsTarget.classList.remove("hidden")
    }
  }

  hideResults() {
    this.resultsTarget.classList.add("hidden")
  }

  clear() {
    this.inputTarget.value = ""
    this.items = []
    this.clearBtnTarget.classList.add("hidden")
    this.hideResults()
    this.inputTarget.focus()
  }

  escapeHtml(str) {
    return String(str || "")
      .replaceAll("&", "&amp;")
      .replaceAll("<", "&lt;")
      .replaceAll(">", "&gt;")
      .replaceAll('"', "&quot;")
  }
}
