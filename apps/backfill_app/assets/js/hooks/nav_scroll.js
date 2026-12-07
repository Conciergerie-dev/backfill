// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

// NavScroll Hook - scrolls the active nav item into view on navigation
export default {
  mounted() {
    this.storageKey = `nav_scroll:${this.el.dataset.navScrollKey || "default"}`
    this._onScroll = () => this.saveScroll()
    this.el.addEventListener("scroll", this._onScroll, { passive: true })
    this.restoreScroll()
  },
  beforeUpdate() {
    const active = this.el.querySelector('[data-active-nav]')
    const viewport = this.el.getBoundingClientRect()
    const item = active?.getBoundingClientRect()
    this.activeWasVisible = item && item.top >= viewport.top && item.bottom <= viewport.bottom
  },
  updated() {
    // Connected mounts can insert bank links above the current page. Keep it
    // visible when it was visible before the patch, without undoing user scroll.
    if (this.activeWasVisible) this.scrollToActive()
    else this.saveScroll()
  },
  destroyed() {
    this.saveScroll()
    this.el.removeEventListener("scroll", this._onScroll)
  },
  saveScroll() {
    sessionStorage.setItem(this.storageKey, String(this.el.scrollTop))
  },
  restoreScroll() {
    requestAnimationFrame(() => {
      const stored = sessionStorage.getItem(this.storageKey)

      if (stored !== null) {
        this.el.scrollTop = Number.parseInt(stored, 10) || 0
      } else {
        this.scrollToActive()
      }

      this.saveScroll()
    })
  },
  scrollToActive() {
    requestAnimationFrame(() => {
      const active = this.el.querySelector('[data-active-nav]')
      if (active) active.scrollIntoView({ block: "nearest" })
      this.saveScroll()
    })
  }
}
