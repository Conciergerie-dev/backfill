// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import {clickAddLine, focusSameColumnNextRow} from "./grid_nav"

// Combobox for the line-items grid item column.
//
// Uses a native <input list> + <datalist> so the option menu is rendered by
// the browser (escapes all CSS stacking contexts — no portal needed). The
// visible input holds the item name; a sibling hidden input holds the item id.
// On change/blur we resolve name → id against the datalist and push
// `line_item_selected` so the server can prefill description + rate.
//
// Clearing the text input clears the hidden id and notifies the server. Text
// that matches no option is cleared from the hidden id on change/blur too —
// otherwise the cell would display one thing and save another — and the input
// is flagged with `combo-unresolved` until it resolves.
const ItemCombobox = {
  mounted() {
    this.textEl = this.el.querySelector('[data-role="item-name"]')
    this.idEl = this.el.querySelector('[data-role="item-id"]')
    this.listEl = this.textEl && document.getElementById(this.textEl.getAttribute("list"))
    if (!this.textEl || !this.idEl) return

    this.nativeListNavigated = false
    this.options = () => this.listEl ? Array.from(this.listEl.querySelectorAll("option")) : []

    this.resolve = (clearUnmatched = false) => {
      const typed = this.textEl.value.trim()
      if (typed === "") {
        this.setUnresolved(false)
        if (this.idEl.value !== "") {
          this.idEl.value = ""
          this.pushItemSelected()
        }
        return
      }
      // Exact (case-insensitive) match against datalist options.
      const match = this.options().find(o => o.value.toLowerCase() === typed.toLowerCase())
      if (match) {
        this.setUnresolved(false)
        const newId = match.dataset.id || ""
        // Normalize the visible text to the canonical option value.
        this.textEl.value = match.value
        if (newId !== this.idEl.value) {
          this.idEl.value = newId
          this.pushItemSelected()
        }
      } else if (clearUnmatched) {
        // The user left the cell with text that matches no item. Keep the
        // text (they may want to add the item) but never keep a stale id —
        // that would display one item and save another.
        this.setUnresolved(true)
        if (this.idEl.value !== "") {
          this.idEl.value = ""
          this.pushItemSelected()
        }
      }
      // No match while still typing → leave text and id alone; we'll try
      // again on the next change/blur.
    }

    this.setUnresolved = (unresolved) => {
      this.textEl.classList.toggle("combo-unresolved", unresolved)
      if (unresolved) {
        this.textEl.title = "No matching item — pick one from the list or add a new item"
      } else {
        this.textEl.removeAttribute("title")
      }
    }

    this.pushItemSelected = () => {
      const index = this.textEl.dataset.index
      // The server handler authoritatively writes item_id, description, and
      // rate into socket.assigns.line_items from this single event — no need
      // to round-trip through phx-change on the hidden input.
      this.pushEvent("line_item_selected", {index: index, item_id: this.idEl.value})
    }

    // Mouse pick from the datalist popup fires `input` on the text field.
    // Keyboard Enter on a highlighted datalist option is trickier: the grid
    // scroll hook preventDefault's Enter on all inputs, which also cancels
    // the datalist commit. So for Enter we do our own matching (exact, then
    // prefix) and stopPropagation so the grid hook never sees the event.
    // The text input has no `name` so form-level phx-change won't serialize
    // it, but the bubble still triggers a validate round-trip. We let that
    // happen — the server's `validate_lines` preserves prefilled
    // rate/description when item_id is unchanged, so the race is harmless.
    this.onInput = () => {
      this.nativeListNavigated = false
      this.resolve()
    }
    this.onChange = () => {
      this.nativeListNavigated = false
      this.resolve(true)
    }
    this.onBlur = () => {
      this.nativeListNavigated = false
      this.resolve(true)
    }

    this.moveToNextCell = () => {
      if (!focusSameColumnNextRow(this.textEl)) clickAddLine(this.el)
    }

    this.onKeyDown = (e) => {
      if (e.key === "ArrowDown" || e.key === "ArrowUp") {
        this.nativeListNavigated = true
        return
      }
      if (e.key !== "Enter") {
        this.nativeListNavigated = false
        return
      }

      if (this.nativeListNavigated && this.options().length > 0) {
        e.stopPropagation()
        this.nativeListNavigated = false

        window.setTimeout(() => {
          this.resolve(true)
          this.moveToNextCell()
        }, 0)
        return
      }

      this.nativeListNavigated = false
      e.preventDefault()
      e.stopPropagation()
      const typed = this.textEl.value.trim().toLowerCase()
      if (typed !== "") {
        const opts = this.options()
        const exact = opts.find(o => o.value.toLowerCase() === typed)
        const prefix = exact || opts.find(o => o.value.toLowerCase().startsWith(typed))
        if (prefix) {
          this.textEl.value = prefix.value
        }
      }
      this.resolve(true)
      // Spreadsheet Enter model: commit and move down to the same column of
      // the next row (the grid scroll hook does the same for plain cells).
      // On the last row, grow the grid instead.
      this.moveToNextCell()
    }

    // The in-cell "+" button opens the add-item panel; ride the typed text
    // along so the panel can prefill the name field.
    this.addBtn = this.el.querySelector("button[phx-click]")
    this.onAddClick = () => {
      this.addBtn.setAttribute("phx-value-name", this.textEl.value.trim())
    }
    if (this.addBtn) this.addBtn.addEventListener("click", this.onAddClick, true)

    this.textEl.addEventListener("input", this.onInput)
    this.textEl.addEventListener("change", this.onChange)
    this.textEl.addEventListener("blur", this.onBlur)
    // Capture phase so we run before the grid's bubble-phase Enter handler.
    this.textEl.addEventListener("keydown", this.onKeyDown, true)
  },
  destroyed() {
    if (!this.textEl) return
    this.textEl.removeEventListener("input", this.onInput)
    this.textEl.removeEventListener("change", this.onChange)
    this.textEl.removeEventListener("blur", this.onBlur)
    this.textEl.removeEventListener("keydown", this.onKeyDown, true)
    if (this.addBtn) this.addBtn.removeEventListener("click", this.onAddClick, true)
  }
}

export default ItemCombobox
