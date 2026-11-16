import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["latitude", "longitude", "error"]
  static values = { failure: String }

  search(event) {
    if (this.ready) {
      this.ready = false
      window.setTimeout(() => {
        this.latitudeTarget.value = ""
        this.longitudeTarget.value = ""
      }, 0)
      return
    }

    event.preventDefault()
    if (!navigator.geolocation) {
      this.errorTarget.textContent = this.failureValue
      return
    }

    navigator.geolocation.getCurrentPosition(
      position => {
        this.latitudeTarget.value = position.coords.latitude
        this.longitudeTarget.value = position.coords.longitude
        this.ready = true
        this.element.requestSubmit()
      },
      () => { this.errorTarget.textContent = this.failureValue },
      { maximumAge: 0, timeout: 10000 }
    )
  }
}
