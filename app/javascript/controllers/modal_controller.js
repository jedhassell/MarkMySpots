import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["dialog"]

  open(event) {
    const name = event.params.name
    this.closeAll()
    const target = this.dialogTargets.find((el) => el.dataset.modalName === name)
    if (target) {
      target.classList.remove("hidden")
      const firstInput = target.querySelector("input:not([readonly]):not([type=hidden])")
      if (firstInput) setTimeout(() => firstInput.focus(), 50)
    }
  }

  backdropClose(event) {
    if (event.target === event.currentTarget) {
      this.closeAll()
    }
  }

  closeAll() {
    this.dialogTargets.forEach((el) => el.classList.add("hidden"))
  }
}
