// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"
import "controllers"

const focusAlert = () => document.querySelector('[role="alert"][tabindex="-1"]')?.focus()

document.addEventListener("turbo:load", focusAlert)
document.addEventListener("DOMContentLoaded", focusAlert, { once: true })
