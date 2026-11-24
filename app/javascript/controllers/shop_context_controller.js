import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  connect() {
    this.restore = (event) => {
      if (event.persisted) window.location.reload()
    }
    window.addEventListener("pageshow", this.restore)
  }

  disconnect() {
    window.removeEventListener("pageshow", this.restore)
  }
}
