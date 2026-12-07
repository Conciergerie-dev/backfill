// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import {afterEach, describe, expect, it} from "vitest"
import LineItemsGridScroll from "./line_items_grid_scroll"

function buildGrid() {
  document.body.innerHTML = `
    <div data-line-items-grid="true">
      <div id="scroll">
        <div id="rows">
          <div data-sortable-item="true" id="row-0">
            <div>1</div>
            <div><input id="r0c1" type="text" /></div>
            <div><input id="r0c2" type="number" /></div>
          </div>
          <div data-sortable-item="true" id="row-1">
            <div>2</div>
            <div><input id="r1c1" type="text" /></div>
            <div><input id="r1c2" type="number" /></div>
          </div>
        </div>
      </div>
      <button type="button" data-role="add-line">Add line</button>
    </div>
  `

  const hook = Object.create(LineItemsGridScroll)
  hook.el = document.querySelector("#scroll")
  hook.el.scrollBy = () => {}
  hook.mounted()
  return hook
}

function pressEnter(el) {
  el.dispatchEvent(new KeyboardEvent("keydown", {key: "Enter", bubbles: true, cancelable: true}))
}

describe("LineItemsGridScroll", () => {
  afterEach(() => {
    document.body.innerHTML = ""
  })

  it("moves focus down a column on Enter", () => {
    buildGrid()
    const input = document.querySelector("#r0c2")
    input.focus()
    pressEnter(input)
    expect(document.activeElement.id).toBe("r1c2")
  })

  it("prevents the default (form submit) for Enter in grid inputs", () => {
    buildGrid()
    const input = document.querySelector("#r0c1")
    const event = new KeyboardEvent("keydown", {key: "Enter", bubbles: true, cancelable: true})
    input.dispatchEvent(event)
    expect(event.defaultPrevented).toBe(true)
  })

  it("clicks add-line on the last row and focuses the new row after the patch", () => {
    const hook = buildGrid()
    let clicks = 0
    document.querySelector('[data-role="add-line"]').addEventListener("click", () => clicks++)

    const input = document.querySelector("#r1c2")
    input.focus()
    pressEnter(input)
    expect(clicks).toBe(1)

    // Simulate the server patch appending a new row, then the hook update.
    const rows = document.querySelector("#rows")
    const newRow = document.createElement("div")
    newRow.setAttribute("data-sortable-item", "true")
    newRow.id = "row-2"
    newRow.innerHTML = `<div>3</div><div><input id="r2c1" type="text" /></div><div><input id="r2c2" type="number" /></div>`
    rows.appendChild(newRow)
    hook.updated()

    expect(document.activeElement.id).toBe("r2c2")
  })
})
