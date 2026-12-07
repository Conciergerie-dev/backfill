// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

// Keeps the scroll position stable across LiveView DOM patches by anchoring on
// the first visible direct child with an ID.
//
// Useful for `phx-update="stream"` lists (and any other scrollable pane) where
// items are inserted/removed above the viewport.
const escapeId = (id) => {
  if (window.CSS && typeof window.CSS.escape === "function") return window.CSS.escape(id)
  return id.replace(/[^a-zA-Z0-9_-]/g, "\\$&")
}

export default {
  mounted() {
    this._anchor = null
    this._pendingIds = []
  },

  beforeUpdate() {
    const el = this.el
    const scrollTop = el.scrollTop
    const viewportHeight = el.clientHeight

    // Direct children are important: streams render direct children with stable IDs.
    const children = Array.from(el.querySelectorAll(":scope > [id]"))

    // Store multiple potential anchors in case the primary one gets removed
    const visibleChildren = children.filter((child) => {
      const top = child.offsetTop
      const bottom = top + child.offsetHeight
      // Child is at least partially visible in viewport
      return bottom > scrollTop && top < scrollTop + viewportHeight
    })

    // Primary anchor: first visible child, or first child whose bottom is past scroll position
    const anchor =
      visibleChildren[0] ||
      children.find((child) => child.offsetTop + child.offsetHeight > scrollTop) ||
      children[0]

    // Store IDs of visible items as fallback anchors
    this._pendingIds = visibleChildren.map((c) => c.id)

    this._anchor = anchor
      ? {
          id: anchor.id,
          offset: anchor.offsetTop - scrollTop,
          scrollTop: scrollTop,
          scrollHeight: el.scrollHeight,
          atTop: scrollTop < 10,
          atBottom: scrollTop + viewportHeight >= el.scrollHeight - 10
        }
      : {scrollTop: scrollTop}
  },

  updated() {
    if (!this._anchor) return

    const el = this.el
    const anchor = this._anchor

    // If we were at the top, stay at the top
    if (anchor.atTop) {
      el.scrollTop = 0
      this._anchor = null
      return
    }

    // If we were at the bottom, stay at the bottom
    if (anchor.atBottom) {
      el.scrollTop = el.scrollHeight - el.clientHeight
      this._anchor = null
      return
    }

    // Try to find the primary anchor element
    if (anchor.id) {
      const anchorEl = el.querySelector(`#${escapeId(anchor.id)}`)
      if (anchorEl) {
        el.scrollTop = anchorEl.offsetTop - anchor.offset
        this._anchor = null
        return
      }
    }

    // Primary anchor not found - try fallback anchors
    for (const id of this._pendingIds) {
      const fallbackEl = el.querySelector(`#${escapeId(id)}`)
      if (fallbackEl) {
        // Position this element roughly in the middle of the viewport
        el.scrollTop = fallbackEl.offsetTop - el.clientHeight / 2
        this._anchor = null
        return
      }
    }

    // No anchors found - use the stored scrollTop, adjusted for content changes
    if (typeof anchor.scrollTop === "number") {
      // If scroll height changed significantly, try to maintain relative position
      const scrollHeightDelta = el.scrollHeight - (anchor.scrollHeight || el.scrollHeight)
      el.scrollTop = Math.max(0, anchor.scrollTop + scrollHeightDelta)
    }

    this._anchor = null
  }
}

