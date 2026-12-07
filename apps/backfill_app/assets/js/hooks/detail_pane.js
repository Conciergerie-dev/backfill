// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import ClickAwayClose from "./click_away_close"

export default {
  mounted() {
    ClickAwayClose.mounted.call(this)
    this.stopResize = () => {
      window.removeEventListener("pointermove", this.resizeMove)
      window.removeEventListener("pointerup", this.stopResize)
      window.removeEventListener("pointercancel", this.stopResize)
    }
    this.setWidth = width => {
      const available = this.el.offsetParent?.clientWidth || this.el.parentElement.clientWidth
      const minimum = Math.min(360, available)
      const next = Math.max(minimum, Math.min(width, available))
      document.documentElement.style.setProperty("--detail-pane-width", `${next}px`)
      this.updateSeparator()
    }
    this.updateSeparator = () => {
      const handle = this.el.querySelector("[data-detail-pane-resizer]")
      if (!handle) return
      const available = this.el.offsetParent?.clientWidth || this.el.parentElement.clientWidth
      handle.setAttribute("aria-valuemin", Math.min(360, available))
      handle.setAttribute("aria-valuemax", available)
      handle.setAttribute("aria-valuenow", Math.round(this.el.getBoundingClientRect().width))
    }
    this.resize = event => {
      if (this.el.dataset.expanded === "true" || !event.target.closest("[data-detail-pane-resizer]")) return
      if (event.type === "keydown") {
        if (!["ArrowLeft", "ArrowRight"].includes(event.key)) return
        event.preventDefault()
        this.setWidth(this.el.getBoundingClientRect().width + (event.key === "ArrowLeft" ? 20 : -20))
        return
      }
      if (event.button !== 0) return
      event.preventDefault()
      this.stopResize()
      this.resizeMove = e => this.setWidth(this.el.getBoundingClientRect().right - e.clientX)
      window.addEventListener("pointermove", this.resizeMove)
      window.addEventListener("pointerup", this.stopResize, {once: true})
      window.addEventListener("pointercancel", this.stopResize, {once: true})
    }
    this.el.addEventListener("pointerdown", this.resize)
    this.el.addEventListener("keydown", this.resize)
    window.addEventListener("resize", this.updateSeparator)
    this.updateSeparator()
  },
  updated() {
    if (this.el.dataset.expanded === "true") this.stopResize()
    this.updateSeparator()
  },
  destroyed() {
    this.stopResize()
    ClickAwayClose.destroyed.call(this)
    this.el.removeEventListener("pointerdown", this.resize)
    this.el.removeEventListener("keydown", this.resize)
    window.removeEventListener("resize", this.updateSeparator)
  }
}
