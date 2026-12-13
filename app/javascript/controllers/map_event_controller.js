import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = {
    action: String,
    marker: Object,
    markerId: Number
  }

  connect() {
    this.dispatch("sync", {
      detail: {
        action: this.actionValue,
        marker: this.hasMarkerValue ? this.markerValue : null,
        markerId: this.hasMarkerIdValue ? this.markerIdValue : null
      }
    })
    this.element.remove()
  }
}
