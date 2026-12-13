import { Controller } from "@hotwired/stimulus"

const WORDS = [
  "alpine", "amber", "atlas", "canyon", "cedar", "comet", "coral", "delta",
  "ember", "fjord", "glacier", "harbor", "horizon", "maple", "river", "summit", "trail", "vista"
]

export default class extends Controller {
  static targets = ["secret"]

  generateSecret() {
    const i1 = Math.floor(Math.random() * WORDS.length)
    let i2 = Math.floor(Math.random() * (WORDS.length - 1))
    if (i2 >= i1) i2 += 1
    const num = Math.floor(1000 + Math.random() * 9000)
    this.secretTarget.value = `${WORDS[i1]}-${WORDS[i2]}-${num}`
    this.secretTarget.focus()
    this.secretTarget.select()
  }
}
