import { Controller } from "@hotwired/stimulus"
import { createConsumer } from "@rails/actioncable"

export default class extends Controller {
  static targets = ["sensitive", "list", "status", "update", "realtimeStatus"]

  static values = {
    url: String,
    loginPath: String,
    latest: String,
    version: String,
    page: Number,
    conversationId: Number,
    channel: String,
    cableEnabled: Boolean,
    grantUrl: String,
    newMessage: String,
    errorMessage: String,
    realtimeErrorMessage: String,
    deniedMessage: String,
    reportDraftMessage: String
  }

  connect() {
    this.active = true
    this.denied ||= false
    this.pendingLatest = false
    this.pendingRefresh = false
    this.request ||= null
    this.generation ||= 0
    this.visibilityHandler = () => this.visibilityChanged()
    this.beforeCacheHandler = () => this.stop()
    document.addEventListener("visibilitychange", this.visibilityHandler)
    document.addEventListener("turbo:before-cache", this.beforeCacheHandler)
    if (this.cableEnabledValue && !this.denied) this.prepareCable()
    this.schedule()
  }

  disconnect() {
    this.stop()
    document.removeEventListener("visibilitychange", this.visibilityHandler)
    document.removeEventListener("turbo:before-cache", this.beforeCacheHandler)
  }

  stop() {
    this.active = false
    this.pendingLatest = false
    this.pendingRefresh = false
    this.cancel()
    this.grantRequest?.abort()
    this.disconnectCable()
  }

  async prepareCable() {
    if (!this.hasGrantUrlValue) {
      this.connectCable()
      return
    }
    if (!this.active || this.denied || document.hidden || this.grantRequest || this.consumer ||
        Date.now() < (this.grantRetryAt || 0)) return

    const request = new AbortController()
    this.grantRequest = request
    try {
      const url = new URL(this.grantUrlValue, window.location.href)
      if (url.origin !== window.location.origin) throw new Error("Invalid grant origin")
      const csrf = document.querySelector("meta[name='csrf-token']")?.content
      const headers = { Accept: "application/json" }
      if (csrf) headers["X-CSRF-Token"] = csrf
      const response = await fetch(url.href, {
        method: "POST", headers, credentials: "same-origin", cache: "no-store", signal: request.signal
      })
      if (!this.active || this.denied || request.signal.aborted) return
      if (response.status !== 204 || response.redirected) {
        this.grantRetryAt = Date.now() + 60000
        this.cableError()
        if ([401, 403, 404].includes(response.status)) this.requestRefresh()
        return
      }
      if (!document.hidden) this.connectCable()
    } catch {
      if (this.active && !request.signal.aborted) {
        this.grantRetryAt = Date.now() + 60000
        this.cableError()
      }
    } finally {
      if (this.grantRequest === request) this.grantRequest = null
    }
  }

  connectCable() {
    const token = {}
    this.cableToken = token
    this.cableConnected = false

    try {
      if (!Number.isSafeInteger(this.conversationIdValue) || this.conversationIdValue < 1) {
        throw new Error("Invalid conversation")
      }

      this.consumer = createConsumer()
      this.subscription = this.consumer.subscriptions.create(
        { channel: this.channelValue, conversation_id: this.conversationIdValue },
        {
          connected: () => {
            if (this.cableToken !== token) return
            this.cableConnected = true
            if (this.hasRealtimeStatusTarget) this.realtimeStatusTarget.textContent = ""
            this.requestRefresh()
          },
          received: data => {
            if (this.cableToken === token && data?.type === "refresh") this.requestRefresh()
          },
          disconnected: () => {
            if (this.cableToken !== token) return
            this.cableConnected = false
            this.cableError()
            this.requestRefresh()
          },
          rejected: () => {
            if (this.cableToken !== token) return
            this.cableConnected = false
            this.cableError()
            this.requestRefresh()
          }
        }
      )
    } catch {
      this.disconnectCable()
      this.cableError()
    }
  }

  disconnectCable() {
    this.cableToken = null
    this.cableConnected = false
    this.subscription?.unsubscribe()
    this.subscription = null
    this.consumer?.disconnect()
    this.consumer = null
  }

  cableError() {
    if (!this.active || this.denied) return
    if (this.hasRealtimeStatusTarget) this.realtimeStatusTarget.textContent = this.realtimeErrorMessageValue
    else this.announce(this.realtimeErrorMessageValue, this.hasUpdateTarget && !this.updateTarget.hidden)
  }

  requestRefresh() {
    if (!this.active || this.denied) return
    if (document.hidden || this.request) {
      this.pendingRefresh = true
    } else {
      this.refresh(false)
    }
  }

  cancel() {
    clearTimeout(this.timer)
    this.timer = null
    this.generation += 1
    this.request?.abort()
  }

  visibilityChanged() {
    if (!this.active || this.denied) return

    if (document.hidden) {
      this.cancel()
      this.grantRequest?.abort()
    } else if (this.cableEnabledValue) {
      if (!this.consumer) this.prepareCable()
      if (this.pendingLatest && !this.request) {
        this.pendingLatest = false
        this.refresh(true)
      } else {
        this.requestRefresh()
      }
    } else if (!this.request) {
      if (this.pendingLatest) {
        this.pendingLatest = false
        this.refresh(true)
      } else {
        this.schedule()
      }
    }
  }

  schedule() {
    clearTimeout(this.timer)
    if (!this.active || this.denied || document.hidden || this.request) return
    this.timer = setTimeout(() => this.refresh(false), this.cableEnabledValue ? 60000 : 10000)
  }

  showLatest(event) {
    event?.preventDefault()
    if (!this.active || this.denied) return

    if (this.hasReportDraft()) {
      this.pendingLatest = false
      this.announce(this.reportDraftMessageValue, true)
      return
    }

    clearTimeout(this.timer)
    if (this.request || document.hidden) {
      this.pendingLatest = true
      if (this.request) this.cancel()
    } else {
      this.refresh(true)
    }
  }

  async refresh(explicit) {
    if (!this.active || this.denied || document.hidden || this.request) return

    clearTimeout(this.timer)
    this.pendingRefresh = false
    const request = new AbortController()
    const generation = this.generation
    this.request = request

    try {
      const url = new URL(this.urlValue, window.location.href)
      if (url.origin !== window.location.origin) throw new Error("Invalid refresh origin")
      if (!explicit && (!Number.isSafeInteger(this.pageValue) || this.pageValue < 1)) {
        throw new Error("Invalid current page")
      }
      url.searchParams.set("page", String(explicit ? 1 : this.pageValue))

      const response = await fetch(url.href, {
        method: "GET",
        headers: { Accept: "application/json" },
        credentials: "same-origin",
        cache: "no-store",
        signal: request.signal
      })
      if (!this.current(request, generation)) return

      if ([401, 403, 404].includes(response.status) || this.redirectedToLogin(response)) {
        this.deny()
        return
      }
      if (response.redirected || !response.ok) throw new Error("Refresh failed")

      const data = await response.json()
      if (!this.current(request, generation)) return
      if (!data || typeof data.html !== "string" || typeof data.version !== "string" ||
          typeof data.latest !== "string" || !Number.isSafeInteger(data.page) || data.page < 1 ||
          (explicit && data.page !== 1)) throw new Error("Invalid refresh response")

      const changed = data.version !== this.versionValue || data.latest !== this.latestValue
      if (explicit && this.hasReportDraft()) {
        this.announce(this.reportDraftMessageValue, true)
      } else if (explicit || (changed && this.pageValue === 1 && data.page === 1 && this.canReplace())) {
        this.replaceList(data, explicit)
      } else if (changed) {
        this.announce(this.newMessageValue, true)
      } else {
        this.announce("", false)
      }
    } catch {
      if (this.current(request, generation)) {
        this.announce(this.errorMessageValue, this.hasUpdateTarget && !this.updateTarget.hidden)
      }
    } finally {
      if (this.request === request) {
        this.request = null
        if (this.hasGrantUrlValue && !this.consumer && !this.grantRequest && !this.denied) this.prepareCable()
        if (this.active && !this.denied && !document.hidden && this.pendingLatest) {
          this.pendingLatest = false
          this.refresh(true)
        } else if (this.active && !this.denied && !document.hidden && this.pendingRefresh) {
          this.refresh(false)
        } else {
          this.schedule()
        }
      }
    }
  }

  current(request, generation) {
    return this.active && !this.denied && !document.hidden &&
      this.request === request && this.generation === generation && !request.signal.aborted
  }

  redirectedToLogin(response) {
    if (!response.redirected || !this.loginPathValue) return false
    try {
      const login = new URL(this.loginPathValue, window.location.href)
      const destination = new URL(response.url, window.location.href)
      return login.origin === window.location.origin && destination.origin === login.origin &&
        destination.pathname === login.pathname
    } catch {
      return false
    }
  }

  canReplace() {
    const rect = this.listTarget.getBoundingClientRect()
    if (rect.top < 0 || rect.top >= window.innerHeight || rect.bottom <= 0 ||
        rect.left >= window.innerWidth || rect.right <= 0) return false
    if (this.listTarget.contains(document.activeElement)) return false

    return !this.hasReportDraft()
  }

  hasReportDraft() {
    return Array.from(this.listTarget.querySelectorAll("form")).some(form =>
      Array.from(form.elements).some(field => {
        if (field.disabled || ["hidden", "submit", "button", "reset", "image"].includes(field.type)) return false
        if (["checkbox", "radio"].includes(field.type)) return field.checked
        if (field.type === "file") return field.files?.length > 0
        if (field.tagName === "SELECT" && field.multiple) {
          return Array.from(field.selectedOptions).some(option => option.value !== "")
        }
        return typeof field.value === "string" && field.value !== ""
      }) || Array.from(form.querySelectorAll("[contenteditable]")).some(field => field.textContent.trim() !== "")
    )
  }

  replaceList(data, explicit) {
    const focused = document.activeElement
    const focusInside = this.listTarget.contains(focused)
    const focusId = focusInside ? focused.id : null
    const scrollPositions = []
    for (let element = this.listTarget; element; element = element.parentElement) {
      scrollPositions.push([element, element.scrollLeft, element.scrollTop])
    }
    const x = window.scrollX
    const y = window.scrollY

    this.listTarget.innerHTML = data.html
    this.pageValue = data.page
    this.versionValue = data.version
    this.latestValue = data.latest
    if (explicit) {
      const url = new URL(window.location.href)
      url.searchParams.set("page", String(data.page))
      window.history.replaceState(window.history.state, "", url.href)
    }
    this.announce("", false)

    if (focusInside || (this.hasUpdateTarget && focused === this.updateTarget)) {
      const replacement = focusId && document.getElementById(focusId)
      if (replacement && this.listTarget.contains(replacement)) replacement.focus({ preventScroll: true })
      else if (this.hasStatusTarget) {
        this.statusTarget.setAttribute("tabindex", "-1")
        this.statusTarget.focus({ preventScroll: true })
      }
    }
    scrollPositions.forEach(([element, left, top]) => {
      element.scrollLeft = left
      element.scrollTop = top
    })
    window.scrollTo(x, y)
  }

  announce(message, showUpdate) {
    if (this.hasStatusTarget) {
      this.statusTarget.setAttribute("role", "status")
      this.statusTarget.setAttribute("aria-live", "polite")
      this.statusTarget.textContent = message
    }
    if (this.hasUpdateTarget) this.updateTarget.hidden = !showUpdate
  }

  deny() {
    this.denied = true
    this.pendingLatest = false
    this.pendingRefresh = false
    this.cancel()
    this.disconnectCable()
    if (this.hasRealtimeStatusTarget) this.realtimeStatusTarget.textContent = ""
    if (this.hasSensitiveTarget) {
      const forms = Array.from(this.sensitiveTarget.querySelectorAll("form"))
      if (this.sensitiveTarget.matches("form")) forms.push(this.sensitiveTarget)
      forms.forEach(form => {
        Array.from(form.elements).forEach(field => { field.disabled = true })
        form.addEventListener("submit", event => event.preventDefault())
      })
      this.sensitiveTarget.querySelectorAll("input, select, textarea, button").forEach(field => {
        field.disabled = true
      })
      this.sensitiveTarget.replaceChildren()
    }
    this.announce(this.deniedMessageValue, false)
  }
}
