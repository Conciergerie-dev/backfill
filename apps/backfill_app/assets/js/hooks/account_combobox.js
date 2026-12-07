// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import {clickAddLine, focusSameColumnNextRow} from "./grid_nav"

// Combobox for COA account cells in line-item grids.
//
// The visible input lets the user search via the browser's native datalist.
// The hidden input keeps the existing form payload as account_id /
// expense_account_id, so LiveView save paths do not need custom handlers.
// Unmatched text never keeps a stale id; the input is flagged with
// `combo-unresolved` until it resolves to an account.
const AccountCombobox = {
  mounted() {
    this.textEl = this.el.querySelector('[data-role="account-name"]')
    this.idEl = this.el.querySelector('[data-role="account-id"]')
    this.listEl = this.textEl && document.getElementById(this.textEl.getAttribute("list"))
    if (!this.textEl || !this.idEl) return

    this.nativeListNavigated = false
    this.options = () => this.listEl ? Array.from(this.listEl.querySelectorAll("option")) : []

    this.setUnresolved = (unresolved) => {
      this.textEl.classList.toggle("combo-unresolved", unresolved)
      if (unresolved) {
        this.textEl.title = "No matching account — pick one from the list"
      } else {
        this.textEl.removeAttribute("title")
      }
    }

    this.resolve = (clearUnmatched = false) => {
      const typed = this.textEl.value.trim()

      if (typed === "") {
        this.idEl.value = ""
        this.setUnresolved(false)
        return
      }

      const match = this.options().find(option => option.value.toLowerCase() === typed.toLowerCase())

      if (match) {
        this.textEl.value = match.value
        this.idEl.value = match.dataset.id || ""
        this.setUnresolved(false)
      } else if (clearUnmatched) {
        this.idEl.value = ""
        this.setUnresolved(true)
      }
    }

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

    this.onKeyDown = (event) => {
      if (event.key === "ArrowDown" || event.key === "ArrowUp") {
        this.nativeListNavigated = true
        return
      }
      if (event.key !== "Enter") {
        this.nativeListNavigated = false
        return
      }

      if (this.nativeListNavigated && this.options().length > 0) {
        event.stopPropagation()
        this.nativeListNavigated = false

        window.setTimeout(() => {
          this.resolve(true)
          this.moveToNextCell()
        }, 0)
        return
      }

      this.nativeListNavigated = false
      event.preventDefault()
      event.stopPropagation()

      const typed = this.textEl.value.trim().toLowerCase()
      if (typed !== "") {
        const options = this.options()
        const exact = options.find(option => option.value.toLowerCase() === typed)
        const prefix = exact || options.find(option => option.value.toLowerCase().startsWith(typed))

        if (prefix) this.textEl.value = prefix.value
      }

      this.resolve(true)
      // Spreadsheet Enter model: commit and move down to the same column of
      // the next row; on the last row, grow the grid.
      this.moveToNextCell()
    }

    this.textEl.addEventListener("input", this.onInput)
    this.textEl.addEventListener("change", this.onChange)
    this.textEl.addEventListener("blur", this.onBlur)
    this.textEl.addEventListener("keydown", this.onKeyDown, true)
  },
  destroyed() {
    if (!this.textEl) return
    this.textEl.removeEventListener("input", this.onInput)
    this.textEl.removeEventListener("change", this.onChange)
    this.textEl.removeEventListener("blur", this.onBlur)
    this.textEl.removeEventListener("keydown", this.onKeyDown, true)
  }
}

export default AccountCombobox
