import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["magicSecret"]

  async copy(event) {
    const text = event.params.text
    const btn = event.currentTarget
    if (!text) return

    await this.writeClipboard(text)
    this.flashButton(btn, "Copied!")
  }

  async copyMagicLink(event) {
    if (!this.hasMagicSecretTarget) return
    const secret = this.magicSecretTarget.value.trim()
    const baseUrl = this.magicSecretTarget.dataset.baseUrl
    const btn = event.currentTarget

    if (!secret) {
      this.magicSecretTarget.focus()
      return
    }

    const url = `${baseUrl}?secret=${encodeURIComponent(secret)}`
    await this.writeClipboard(url)
    this.flashButton(btn, "Link Copied!")
  }

  async writeClipboard(text) {
    if (navigator.clipboard && window.isSecureContext) {
      await navigator.clipboard.writeText(text)
    } else {
      const textarea = document.createElement("textarea")
      textarea.value = text
      textarea.style.position = "fixed"
      textarea.style.opacity = "0"
      document.body.appendChild(textarea)
      textarea.select()
      document.execCommand("copy")
      textarea.remove()
    }
  }

  flashButton(btn, label) {
    const original = btn.textContent
    btn.textContent = label
    setTimeout(() => {
      btn.textContent = original
    }, 1800)
  }
}
