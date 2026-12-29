import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  reveal(event) {
    const navigation = this.element.getBoundingClientRect()
    const target = event.target.getBoundingClientRect()

    if (target.left < navigation.left) {
      this.element.scrollLeft -= navigation.left - target.left
    } else if (target.right > navigation.right) {
      this.element.scrollLeft += target.right - navigation.right
    }
  }
}
