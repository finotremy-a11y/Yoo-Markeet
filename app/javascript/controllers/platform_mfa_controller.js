import { Controller } from "@hotwired/stimulus"
import { credentialToJSON, requestOptionsFromJSON } from "controllers/webauthn"

export default class extends Controller {
  static targets = ["button", "message"]
  static values = { optionsUrl: String, createUrl: String, failureMessage: String, cancelMessage: String }

  async authenticate() {
    this.buttonTarget.disabled = true
    this.messageTarget.textContent = ""

    try {
      if (!window.PublicKeyCredential || !navigator.credentials) throw new Error()
      const csrfToken = document.querySelector("meta[name='csrf-token']").content
      const headers = { "X-CSRF-Token": csrfToken, Accept: "application/json" }
      const optionsResponse = await fetch(this.optionsUrlValue, { credentials: "same-origin", headers })
      const options = await optionsResponse.json()
      if (!optionsResponse.ok) throw new Error(options.error)

      const credential = await navigator.credentials.get({ publicKey: requestOptionsFromJSON(options) })
      const response = await fetch(this.createUrlValue, {
        method: "POST",
        credentials: "same-origin",
        headers: { ...headers, "Content-Type": "application/json" },
        body: JSON.stringify({ publicKeyCredential: credentialToJSON(credential) }),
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
