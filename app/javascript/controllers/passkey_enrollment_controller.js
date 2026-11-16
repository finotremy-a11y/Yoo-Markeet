import { Controller } from "@hotwired/stimulus"
import { creationOptionsFromJSON, credentialToJSON } from "controllers/webauthn"

export default class extends Controller {
  static targets = ["button", "message", "password"]
  static values = { optionsUrl: String, createUrl: String, failureMessage: String, cancelMessage: String }

  async register() {
    this.buttonTarget.disabled = true
    this.messageTarget.textContent = ""

    try {
      if (!window.PublicKeyCredential || !navigator.credentials) throw new Error()
      const csrfToken = document.querySelector("meta[name='csrf-token']").content
      const headers = { "Content-Type": "application/json", "X-CSRF-Token": csrfToken, Accept: "application/json" }
      const optionsResponse = await fetch(this.optionsUrlValue, {
        method: "POST",
        credentials: "same-origin",
        headers,
        body: JSON.stringify({ current_password: this.passwordTarget.value }),
      })
      const options = await optionsResponse.json()
      if (!optionsResponse.ok) throw new Error(options.error)

      const credential = await navigator.credentials.create({ publicKey: creationOptionsFromJSON(options) })
      const response = await fetch(this.createUrlValue, {
        method: "POST",
        credentials: "same-origin",
        headers,
        body: JSON.stringify({ current_password: this.passwordTarget.value, publicKeyCredential: credentialToJSON(credential) }),
      })
      const result = await response.json()
      if (!response.ok) throw new Error(result.error)
      window.location.assign(result.redirect_url)
    } catch (error) {
      this.messageTarget.textContent = error.name === "NotAllowedError" ? this.cancelMessageValue : (error.message || this.failureMessageValue)
    } finally {
      this.buttonTarget.disabled = false
    }
  }
}
