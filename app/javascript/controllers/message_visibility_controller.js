import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["sensitive", "status"]
  static values = {
    url: String,
    shopContextVersion: Number,
    errorMessage: String,
    unsupportedMessage: String,
    deniedMessage: String
  }

  connect() {
    this.active = true
    this.timers = new Map()
    this.pending = new Set()
    this.request = null
    this.retryTimer = null
    this.updateHandler = () => this.scheduleUpdate()
    this.activityHandler = () => this.activityChanged()
    this.beforeCacheHandler = () => this.stop()
    document.addEventListener("visibilitychange", this.activityHandler)
    window.addEventListener("focus", this.activityHandler)
    window.addEventListener("blur", this.activityHandler)
    window.addEventListener("scroll", this.updateHandler, true)
    window.addEventListener("resize", this.updateHandler)
    document.addEventListener("turbo:before-cache", this.beforeCacheHandler)

    if (!("IntersectionObserver" in window)) {
      this.announce(this.unsupportedMessageValue)
      return
    }

    this.observer = new IntersectionObserver(() => this.scheduleUpdate(), { threshold: [0, 0.5, 1] })
    this.mutations = new MutationObserver(() => this.observeMessages())
    this.mutations.observe(this.sensitiveTarget, {
      childList: true, subtree: true, attributes: true, attributeFilter: ["class", "style", "hidden"]
    })
    this.observeMessages()
  }

  disconnect() {
    this.stop()
    document.removeEventListener("visibilitychange", this.activityHandler)
    window.removeEventListener("focus", this.activityHandler)
    window.removeEventListener("blur", this.activityHandler)
    window.removeEventListener("scroll", this.updateHandler, true)
    window.removeEventListener("resize", this.updateHandler)
    document.removeEventListener("turbo:before-cache", this.beforeCacheHandler)
  }

  stop() {
    this.active = false
    this.observer?.disconnect()
    this.mutations?.disconnect()
    cancelAnimationFrame(this.frame)
    clearTimeout(this.retryTimer)
    this.cancelTimers()
    this.pending.clear()
    this.request?.abort()
  }

  activityChanged() {
    if (!this.isActive()) {
      this.cancelTimers()
      this.pending.clear()
      this.request?.abort()
    } else {
      this.scheduleUpdate()
    }
  }

  isActive() {
    return this.active && !document.hidden && document.hasFocus() && this.element.isConnected
  }

  observeMessages() {
    if (!this.active || !this.observer) return
    this.observer.disconnect()
    this.sensitiveTarget.querySelectorAll("[data-message-visibility-id]").forEach(element => this.observer.observe(element))
    this.scheduleUpdate()
  }

  scheduleUpdate() {
    if (!this.active || this.frame) return
    this.frame = requestAnimationFrame(() => {
      this.frame = null
      this.updateTimers()
    })
  }

  updateTimers() {
    if (!this.isActive() || this.retryTimer) {
      this.cancelTimers()
      return
    }

    const messages = Array.from(this.sensitiveTarget.querySelectorAll("[data-message-visibility-id]"))
    for (const [element, timer] of this.timers) {
      if (!messages.includes(element) || !this.visible(element)) {
        clearTimeout(timer)
        this.timers.delete(element)
      }
    }
    messages.forEach(element => {
      if (!this.visible(element) || this.timers.has(element) || this.pending.has(element)) return
      const timer = setTimeout(() => {
        this.timers.delete(element)
        if (this.isActive() && this.visible(element)) {
          this.pending.add(element)
          this.flush()
        }
      }, 1000)
      this.timers.set(element, timer)
    })
  }

  cancelTimers() {
    this.timers?.forEach(timer => clearTimeout(timer))
    this.timers?.clear()
  }

  visible(element) {
    if (!element.isConnected || !this.sensitiveTarget.contains(element)) return false
    const rect = element.getBoundingClientRect()
    if (rect.height <= 0 || rect.width <= 0) return false

    let top = Math.max(0, rect.top)
    let bottom = Math.min(window.innerHeight, rect.bottom)
    let left = Math.max(0, rect.left)
    let right = Math.min(window.innerWidth, rect.right)
    for (let ancestor = element; ancestor; ancestor = ancestor.parentElement) {
      const style = getComputedStyle(ancestor)
      if (style.display === "none" || style.visibility !== "visible" || Number(style.opacity) === 0) return false
      if (ancestor === element) continue
      const bounds = ancestor.getBoundingClientRect()
      if (["hidden", "clip", "scroll", "auto"].includes(style.overflowY)) {
        top = Math.max(top, bounds.top)
        bottom = Math.min(bottom, bounds.bottom)
      }
      if (["hidden", "clip", "scroll", "auto"].includes(style.overflowX)) {
        left = Math.max(left, bounds.left)
        right = Math.min(right, bounds.right)
      }
    }
    return bottom - top >= Math.min(rect.height, window.innerHeight) / 2 && right - left >= rect.width / 2
  }

  async flush() {
    if (!this.isActive() || this.request || this.retryTimer) return
    const elements = Array.from(this.pending).filter(element => this.visible(element)).slice(0, 20)
    this.pending.clear()
    if (elements.length === 0) return

    const request = new AbortController()
    this.request = request
    try {
      const url = new URL(this.urlValue, window.location.href)
      const csrf = document.querySelector("meta[name='csrf-token']")?.content
      if (url.origin !== window.location.origin) throw new Error("Invalid receipt request")
      const headers = { "Content-Type": "application/json", Accept: "application/json" }
      if (csrf) headers["X-CSRF-Token"] = csrf
      const response = await fetch(url.href, {
        method: "POST",
        headers,
        credentials: "same-origin",
        cache: "no-store",
        signal: request.signal,
        body: JSON.stringify({
          message_ids: elements.map(element => element.dataset.messageVisibilityId),
          shop_context_version: this.shopContextVersionValue
        })
      })
      if (!this.active || request.signal.aborted) return
      if ([401, 403, 404].includes(response.status)) {
        this.deny()
        return
      }
      if (response.status === 409) {
        this.application.getControllerForElementAndIdentifier(this.element, "conversation-refresh")?.requestRefresh()
      }
      if (response.redirected || response.status !== 204) throw new Error("Receipt failed")
      elements.forEach(element => delete element.dataset.messageVisibilityId)
      this.announce("")
    } catch (error) {
      if (this.active && !request.signal.aborted) {
        this.announce(this.errorMessageValue)
        this.retryTimer = setTimeout(() => {
          this.retryTimer = null
          this.scheduleUpdate()
        }, 5000)
      }
    } finally {
      if (this.request === request) {
        this.request = null
        if (this.pending.size) this.flush()
        this.scheduleUpdate()
      }
    }
  }

  deny() {
    const refresh = this.application.getControllerForElementAndIdentifier(this.element, "conversation-refresh")
    this.stop()
    if (refresh) {
      refresh.deny()
    } else {
      this.sensitiveTarget.querySelectorAll("input, select, textarea, button").forEach(field => { field.disabled = true })
      this.sensitiveTarget.replaceChildren()
    }
    this.announce(this.deniedMessageValue)
  }

  announce(message) {
    if (this.hasStatusTarget) this.statusTarget.textContent = message
  }
}
