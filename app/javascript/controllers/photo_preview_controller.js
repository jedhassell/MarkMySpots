import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["input", "list"]

  preview() {
    const files = Array.from(this.inputTarget.files || [])
    this.listTarget.innerHTML = ""

    if (files.length === 0) {
      this.listTarget.classList.add("hidden")
      return
    }

    this.listTarget.classList.remove("hidden")
    files.forEach((file) => {
      if (!file.type.startsWith("image/")) return
      const reader = new FileReader()
      reader.onload = (e) => {
        const div = document.createElement("div")
        div.className = "relative rounded-md overflow-hidden bg-[#EDE7DA] aspect-square border border-[#E3DCCD]"
        const img = document.createElement("img")
        img.src = e.target.result
        img.className = "w-full h-full object-cover"
        img.alt = "Photo preview"
        div.appendChild(img)
        this.listTarget.appendChild(div)
      }
      reader.readAsDataURL(file)
    })
  }
}
