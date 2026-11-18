import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = [
    "kind",
    "category",
    "groups",
    "explicitUsers",
    "shop",
    "profileHint",
    "followersHint"
  ]

  static values = {
    scope: String
  }

  connect() {
    this.update()
  }

  update() {
    const kind = this.kindTarget.value
    if (this.hasGroupsTarget) this.toggle(this.groupsTarget, kind === "groups")
    if (this.hasExplicitUsersTarget) this.toggle(this.explicitUsersTarget, kind === "platform_users")
    if (this.hasShopTarget) this.toggle(this.shopTarget, kind === "platform_shop_accounts")
    if (this.hasProfileHintTarget) {
      this.toggle(this.profileHintTarget,
        this.scopeValue === "platform" && !["platform_users", "platform_shop_accounts"].includes(kind))
    }
    if (this.hasFollowersHintTarget) this.toggle(this.followersHintTarget, kind === "shop_followers")

    const allowedCategories = this.scopeValue === "platform" || kind !== "groups" ?
      ["shop_news", "promotions"] : ["group_announcements", "promotions"]
    const availableOptions = Array.from(this.categoryTarget.options)
      .filter(option => allowedCategories.includes(option.value))
    Array.from(this.categoryTarget.options).forEach(option => {
      option.hidden = !allowedCategories.includes(option.value)
      option.disabled = option.hidden
    })
    if (!allowedCategories.includes(this.categoryTarget.value)) {
      this.categoryTarget.value = availableOptions[0]?.value || ""
    }
  }

  toggle(element, visible) {
    element.hidden = !visible
    element.querySelectorAll("input, select, textarea").forEach(field => {
      field.disabled = !visible
    })
  }
}
