// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

// Draggable divider between the form and preview panes of the fullscreen
// editor. On desktop (>= lg), the form pane gets a fixed width driven by an
// inline style the hook controls; the preview pane flexes to fill the rest.
// On mobile the panes stack vertically and the handle/width are ignored.
//
// The chosen width is persisted to localStorage so it survives reloads.
const STORAGE_KEY = "fullscreen-editor-form-pane-pct"
const DEFAULT_PCT = 45
const MIN_PCT = 25
const MAX_PCT = 75
const DESKTOP_MQ = "(min-width: 1024px)"

const ResizablePanes = {
  mounted() {
    this.formPane = this.el.querySelector('[data-pane="form"]')
    this.handle = this.el.querySelector('[data-resize-handle]')
    if (!this.formPane || !this.handle) return

    const stored = Number(localStorage.getItem(STORAGE_KEY))
    this.pct = Number.isFinite(stored) && stored >= MIN_PCT && stored <= MAX_PCT
      ? stored
      : DEFAULT_PCT

    this.mq = window.matchMedia(DESKTOP_MQ)
    this.applyWidth = () => {
      if (this.mq.matches) {
        this.formPane.style.width = `${this.pct}%`
        this.formPane.style.flex = "none"
      } else {
        this.formPane.style.width = ""
        this.formPane.style.flex = ""
      }
    }
    this.applyWidth()
    this.onMqChange = () => this.applyWidth()
    this.mq.addEventListener("change", this.onMqChange)

    this.onPointerDown = (e) => {
      if (!this.mq.matches) return
      if (e.button !== 0 && e.pointerType === "mouse") return
      e.preventDefault()
      this.handle.setPointerCapture(e.pointerId)
      document.body.style.cursor = "col-resize"
      document.body.style.userSelect = "none"

      const onMove = (ev) => {
        const rect = this.el.getBoundingClientRect()
        const raw = ((ev.clientX - rect.left) / rect.width) * 100
        const clamped = Math.max(MIN_PCT, Math.min(MAX_PCT, raw))
        this.pct = clamped
        this.applyWidth()
      }
      const onUp = (ev) => {
        try { this.handle.releasePointerCapture(ev.pointerId) } catch (_) {}
        document.body.style.cursor = ""
        document.body.style.userSelect = ""
        localStorage.setItem(STORAGE_KEY, String(Math.round(this.pct * 10) / 10))
        this.handle.removeEventListener("pointermove", onMove)
        this.handle.removeEventListener("pointerup", onUp)
        this.handle.removeEventListener("pointercancel", onUp)
      }
      this.handle.addEventListener("pointermove", onMove)
      this.handle.addEventListener("pointerup", onUp)
      this.handle.addEventListener("pointercancel", onUp)
    }

    this.onDoubleClick = () => {
      if (!this.mq.matches) return
      this.pct = DEFAULT_PCT
      this.applyWidth()
      localStorage.setItem(STORAGE_KEY, String(DEFAULT_PCT))
    }

    this.handle.addEventListener("pointerdown", this.onPointerDown)
    this.handle.addEventListener("dblclick", this.onDoubleClick)
  },
  updated() {
    // LiveView DOM morphing strips inline styles set by JS. Re-apply after
    // each server patch so the chosen pane width survives form validation
    // round-trips.
    this.formPane = this.el.querySelector('[data-pane="form"]')
    if (this.formPane && this.mq) this.applyWidth()
  },
  destroyed() {
    if (this.mq && this.onMqChange) this.mq.removeEventListener("change", this.onMqChange)
    if (this.handle && this.onPointerDown) this.handle.removeEventListener("pointerdown", this.onPointerDown)
    if (this.handle && this.onDoubleClick) this.handle.removeEventListener("dblclick", this.onDoubleClick)
  }
}

export default ResizablePanes
