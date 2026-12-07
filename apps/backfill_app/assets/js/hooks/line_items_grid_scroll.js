// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import {clickAddLine, columnIndexOf, focusCellAt, focusSameColumnNextRow, gridRoot} from "./grid_nav"

// Grid-wide behavior for the line-items grid scroll container:
//
// - Adds a "grid-scrolled" class once the user scrolls horizontally so the
//   frozen-left column boundary shadow appears, and a "grid-overflow-right"
//   class while more columns are hidden to the right so the sticky actions
//   column casts a shadow.
// - Spreadsheet Enter key model: the grid lives inside a <form> with
//   phx-submit, so a plain Enter keypress in a single-line input would submit
//   the whole document. Instead, Enter commits the cell and moves focus down
//   to the same column of the next row; on the last row it clicks "Add line"
//   and focuses the new row once the server patch lands.
// - Keeps the focused cell visible horizontally (Tab/Shift+Tab/click under
//   the frozen column).
const LineItemsGridScroll = {
  mounted() {
    this.pendingFocusCol = null

    this.update = () => {
      if (this.el.scrollLeft > 2) {
        this.el.classList.add("grid-scrolled")
      } else {
        this.el.classList.remove("grid-scrolled")
      }
      const overflowRight =
        this.el.scrollLeft + this.el.clientWidth < this.el.scrollWidth - 2
      this.el.classList.toggle("grid-overflow-right", overflowRight)
    }
    this.el.addEventListener("scroll", this.update, {passive: true})
    window.addEventListener("resize", this.update, {passive: true})
    this.update()

    this.onKeyDown = (e) => {
      if (e.key !== "Enter") return
      const t = e.target
      if (!t || !t.tagName) return
      // Allow Enter in textareas and on buttons (e.g., SearchableSelect option items).
      if (t.tagName === "TEXTAREA") return
      if (t.tagName === "BUTTON") return
      if (t.tagName === "SELECT") {
        e.preventDefault()
        return
      }
      if (t.tagName === "INPUT") {
        e.preventDefault()
        this.moveDown(t)
      }
    }
    this.el.addEventListener("keydown", this.onKeyDown)

    // After "Add line" (button click or Enter on the last row) the new row
    // only exists once the server patch lands; focus it from updated().
    const root = gridRoot(this.el)
    this.onRootClick = (e) => {
      if (!e.target.closest || !e.target.closest('[data-role="add-line"]')) return
      if (this.pendingFocusCol === null) this.pendingFocusCol = 1
    }
    if (root) root.addEventListener("click", this.onRootClick)

    // Keep the focused cell visible horizontally. Triggered by Tab, Shift+Tab,
    // or mouse click on a cell that's scrolled out of view. Uses the width of
    // the frozen-last column as the effective left edge so we don't scroll a
    // cell "under" the sticky frozen column.
    this.onFocusIn = (e) => {
      const el = e.target
      if (!el || !(el instanceof HTMLElement)) return
      // Only care about focusable cell inputs, not the scroll container itself.
      const tag = el.tagName
      if (tag !== "INPUT" && tag !== "SELECT" && tag !== "TEXTAREA" && tag !== "BUTTON") return
      // Frozen/sticky columns are always visible — nothing to scroll for them.
      const frozenAncestor = el.closest(".frozen-last, .frozen-right, [class*='sticky']")
      if (frozenAncestor && frozenAncestor !== this.el) return

      const containerRect = this.el.getBoundingClientRect()
      const elRect = el.getBoundingClientRect()

      const frozenLast = this.el.querySelector(".frozen-last")
      const leftEdge = frozenLast
        ? frozenLast.getBoundingClientRect().right
        : containerRect.left
      const frozenRight = this.el.querySelector(".frozen-right")
      const rightEdge = frozenRight
        ? frozenRight.getBoundingClientRect().left
        : containerRect.right

      const pad = 8
      let delta = 0
      if (elRect.left < leftEdge + pad) {
        delta = elRect.left - (leftEdge + pad)
      } else if (elRect.right > rightEdge - pad) {
        delta = elRect.right - (rightEdge - pad)
      }
      if (delta !== 0) {
        this.el.scrollBy({left: delta, behavior: "smooth"})
      }
    }
    this.el.addEventListener("focusin", this.onFocusIn)
  },

  moveDown(input) {
    if (focusSameColumnNextRow(input)) return
    const colIdx = columnIndexOf(input)
    if (colIdx === null) return
    this.pendingFocusCol = colIdx
    if (!clickAddLine(this.el)) this.pendingFocusCol = null
  },

  updated() {
    this.update()
    if (this.pendingFocusCol === null) return
    const rows = this.el.querySelectorAll("[data-sortable-item]")
    const last = rows[rows.length - 1]
    if (last) focusCellAt(last, this.pendingFocusCol)
    this.pendingFocusCol = null
  },

  destroyed() {
    this.el.removeEventListener("scroll", this.update)
    window.removeEventListener("resize", this.update)
    this.el.removeEventListener("keydown", this.onKeyDown)
    this.el.removeEventListener("focusin", this.onFocusIn)
    const root = gridRoot(this.el)
    if (root && this.onRootClick) root.removeEventListener("click", this.onRootClick)
  }
}

export default LineItemsGridScroll
