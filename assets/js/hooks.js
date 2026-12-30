// Shows the time left. The device's clock may be wrong, so the current time is the
// server's, moved forward by the browser's monotonic timer since it was received.
const Countdown = {
  mounted() {
    this.previous = Infinity
    this.sync()
    this.timer = setInterval(() => this.draw(), 250)
  },
  updated() { this.sync() },
  destroyed() { clearInterval(this.timer) },

  sync() {
    if (this.el.dataset.serverNow !== this.serverNow) {
      this.serverNow = this.el.dataset.serverNow
      this.receivedAt = performance.now()
    }
    this.draw()
  },

  draw() {
    const now = Number(this.serverNow) + performance.now() - this.receivedAt
    const left = Math.max(Math.ceil((Number(this.el.dataset.endsAt) - now) / 1000), 0)
    const text = left === 0 ? "ending…" : format(left)
    if (this.el.textContent !== text) this.el.textContent = text
    this.announce(left)
    this.previous = left
  },

  // Only at these two moments, because a countdown read aloud would be unbearable.
  announce(left) {
    const announcer = document.getElementById(this.el.dataset.announcer)
    if (!announcer || this.previous === Infinity) return
    for (const [limit, text] of [[60, "One minute left."], [10, "Ten seconds left."]]) {
      if (this.previous > limit && left <= limit && left > 0) announcer.textContent = text
    }
  },
}

function format(seconds) {
  const days = Math.floor(seconds / 86400)
  const two = number => String(number).padStart(2, "0")
  const hours = Math.floor(seconds / 3600) % 24
  const clock = `${two(Math.floor(seconds / 60) % 60)}:${two(seconds % 60)}`
  if (days > 0) return `${days}d ${hours}h`
  return hours > 0 ? `${hours}:${clock}` : clock
}

// Disabling the form while a bid is sent drops the keyboard focus. This puts it back.
const BidForm = {
  mounted() {
    this.handleEvent("bid-accepted", () => {
      const amount = this.el.querySelector("#bid-amount")
      if (amount) amount.value = ""
    })
  },
  beforeUpdate() {
    if (this.el.contains(document.activeElement)) this.focused = document.activeElement.id
  },
  updated() {
    const lost = !document.activeElement || document.activeElement === document.body
    const element = this.focused && document.getElementById(this.focused)
    if (!lost) {
      if (!this.el.contains(document.activeElement)) this.focused = null
    } else if (element && !element.matches(":disabled")) {
      element.focus()
    }
  },
}

export default {Countdown, BidForm}
