// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import {afterEach, describe, expect, it} from "vitest"
import AccountCombobox from "./account_combobox"

function mountCombobox({id = "", name = ""} = {}) {
  document.body.innerHTML = `
    <div data-line-items-grid="true">
      <div id="rows">
        <div data-sortable-item="true" id="row-0">
          <div>1</div>
          <div>
            <div id="combo">
              <input type="hidden" data-role="account-id" value="${id}" />
              <input type="text" data-role="account-name" list="account-list" value="${name}" />
              <datalist id="account-list">
                <option value="Consulting Income" data-id="account_1"></option>
                <option value="Software Revenue" data-id="account_2"></option>
              </datalist>
            </div>
          </div>
        </div>
      </div>
    </div>
  `

  const hook = Object.create(AccountCombobox)
  hook.el = document.querySelector("#combo")
  hook.mounted()
  return hook
}

describe("AccountCombobox", () => {
  afterEach(() => {
    document.body.innerHTML = ""
  })

  it("lets native datalist Enter commit a keyboard-highlighted option", async () => {
    mountCombobox()
    const grid = document.querySelector('[data-line-items-grid="true"]')
    const text = document.querySelector('[data-role="account-name"]')
    const idEl = document.querySelector('[data-role="account-id"]')
    let bubbledToGrid = false

    grid.addEventListener("keydown", () => {
      bubbledToGrid = true
    })

    text.dispatchEvent(new KeyboardEvent("keydown", {key: "ArrowDown", bubbles: true, cancelable: true}))
    bubbledToGrid = false

    const event = new KeyboardEvent("keydown", {key: "Enter", bubbles: true, cancelable: true})
    text.dispatchEvent(event)
    text.value = "Software Revenue"
    await new Promise(resolve => window.setTimeout(resolve, 0))

    expect(event.defaultPrevented).toBe(false)
    expect(bubbledToGrid).toBe(false)
    expect(idEl.value).toBe("account_2")
  })

  it("keeps typed-prefix Enter on the spreadsheet path", () => {
    mountCombobox()
    const grid = document.querySelector('[data-line-items-grid="true"]')
    const text = document.querySelector('[data-role="account-name"]')
    const idEl = document.querySelector('[data-role="account-id"]')
    let bubbledToGrid = false

    grid.addEventListener("keydown", () => {
      bubbledToGrid = true
    })

    text.value = "Soft"
    const event = new KeyboardEvent("keydown", {key: "Enter", bubbles: true, cancelable: true})
    text.dispatchEvent(event)

    expect(event.defaultPrevented).toBe(true)
    expect(bubbledToGrid).toBe(false)
    expect(text.value).toBe("Software Revenue")
    expect(idEl.value).toBe("account_2")
  })
})
