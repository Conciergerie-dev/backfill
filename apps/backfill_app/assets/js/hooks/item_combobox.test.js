// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import {afterEach, describe, expect, it} from "vitest"
import ItemCombobox from "./item_combobox"

function mountCombobox({id = "item_1", name = "Widget"} = {}) {
  document.body.innerHTML = `
    <div data-line-items-grid="true">
      <div id="rows">
        <div data-sortable-item="true" id="row-0">
          <div>1</div>
          <div>
            <div id="combo">
              <input type="hidden" data-role="item-id" value="${id}" />
              <input type="text" data-role="item-name" list="item-list" data-index="0" value="${name}" />
              <datalist id="item-list">
                <option value="Widget" data-id="item_1"></option>
                <option value="Gadget" data-id="item_2"></option>
              </datalist>
            </div>
          </div>
        </div>
      </div>
    </div>
  `

  const hook = Object.create(ItemCombobox)
  hook.el = document.querySelector("#combo")
  hook.pushed = []
  hook.pushEvent = (event, payload) => hook.pushed.push({event, payload})
  hook.mounted()
  return hook
}

describe("ItemCombobox", () => {
  afterEach(() => {
    document.body.innerHTML = ""
  })

  it("clears a stale id when the text matches no option on blur", () => {
    const hook = mountCombobox()
    const text = document.querySelector('[data-role="item-name"]')
    const idEl = document.querySelector('[data-role="item-id"]')

    text.value = "Widget Deluxe"
    text.dispatchEvent(new Event("blur"))

    expect(idEl.value).toBe("")
    expect(text.classList.contains("combo-unresolved")).toBe(true)
    expect(hook.pushed).toEqual([
      {event: "line_item_selected", payload: {index: "0", item_id: ""}}
    ])
  })

  it("keeps the id while the user is still typing", () => {
    const hook = mountCombobox()
    const text = document.querySelector('[data-role="item-name"]')
    const idEl = document.querySelector('[data-role="item-id"]')

    text.value = "Widg"
    text.dispatchEvent(new Event("input"))

    expect(idEl.value).toBe("item_1")
    expect(text.classList.contains("combo-unresolved")).toBe(false)
    expect(hook.pushed).toEqual([])
  })

  it("resolves case-insensitive matches, normalizes text, and clears the flag", () => {
    const hook = mountCombobox()
    const text = document.querySelector('[data-role="item-name"]')
    const idEl = document.querySelector('[data-role="item-id"]')

    text.value = "gadget"
    text.dispatchEvent(new Event("blur"))

    expect(idEl.value).toBe("item_2")
    expect(text.value).toBe("Gadget")
    expect(text.classList.contains("combo-unresolved")).toBe(false)
    expect(hook.pushed).toEqual([
      {event: "line_item_selected", payload: {index: "0", item_id: "item_2"}}
    ])
  })

  it("clears the id and notifies when the text is emptied", () => {
    const hook = mountCombobox()
    const text = document.querySelector('[data-role="item-name"]')
    const idEl = document.querySelector('[data-role="item-id"]')

    text.value = ""
    text.dispatchEvent(new Event("blur"))

    expect(idEl.value).toBe("")
    expect(hook.pushed).toEqual([
      {event: "line_item_selected", payload: {index: "0", item_id: ""}}
    ])
  })

  it("lets native datalist Enter commit a keyboard-highlighted option", async () => {
    const hook = mountCombobox({id: "", name: ""})
    const grid = document.querySelector('[data-line-items-grid="true"]')
    const text = document.querySelector('[data-role="item-name"]')
    const idEl = document.querySelector('[data-role="item-id"]')
    let bubbledToGrid = false

    grid.addEventListener("keydown", () => {
      bubbledToGrid = true
    })

    text.dispatchEvent(new KeyboardEvent("keydown", {key: "ArrowDown", bubbles: true, cancelable: true}))
    bubbledToGrid = false

    const event = new KeyboardEvent("keydown", {key: "Enter", bubbles: true, cancelable: true})
    text.dispatchEvent(event)
    text.value = "Gadget"
    await new Promise(resolve => window.setTimeout(resolve, 0))

    expect(event.defaultPrevented).toBe(false)
    expect(bubbledToGrid).toBe(false)
    expect(idEl.value).toBe("item_2")
    expect(hook.pushed).toEqual([
      {event: "line_item_selected", payload: {index: "0", item_id: "item_2"}}
    ])
  })

  it("keeps typed-prefix Enter on the spreadsheet path", () => {
    const hook = mountCombobox({id: "", name: ""})
    const grid = document.querySelector('[data-line-items-grid="true"]')
    const text = document.querySelector('[data-role="item-name"]')
    const idEl = document.querySelector('[data-role="item-id"]')
    let bubbledToGrid = false

    grid.addEventListener("keydown", () => {
      bubbledToGrid = true
    })

    text.value = "Gad"
    const event = new KeyboardEvent("keydown", {key: "Enter", bubbles: true, cancelable: true})
    text.dispatchEvent(event)

    expect(event.defaultPrevented).toBe(true)
    expect(bubbledToGrid).toBe(false)
    expect(text.value).toBe("Gadget")
    expect(idEl.value).toBe("item_2")
    expect(hook.pushed).toEqual([
      {event: "line_item_selected", payload: {index: "0", item_id: "item_2"}}
    ])
  })
})
