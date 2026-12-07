// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import {afterEach, describe, expect, it} from "vitest"
import {clickAddLine, columnIndexOf, focusCellAt, focusSameColumnNextRow} from "./grid_nav"

function buildGrid() {
  document.body.innerHTML = `
    <div data-line-items-grid="true">
      <div id="rows">
        <div data-sortable-item="true" id="row-0">
          <div>1</div>
          <div><input id="r0c1" type="text" /></div>
          <div><input id="r0c2" type="number" /></div>
          <div><button type="button">x</button></div>
        </div>
        <div data-sortable-item="true" id="row-1">
          <div>2</div>
          <div><input id="r1c1" type="text" /></div>
          <div><input id="r1c2" type="number" /></div>
          <div><button type="button">x</button></div>
        </div>
      </div>
      <button type="button" data-role="add-line">Add line</button>
    </div>
  `
}

describe("grid_nav", () => {
  afterEach(() => {
    document.body.innerHTML = ""
  })

  it("computes the column index from the row's direct children", () => {
    buildGrid()
    expect(columnIndexOf(document.querySelector("#r0c1"))).toBe(1)
    expect(columnIndexOf(document.querySelector("#r1c2"))).toBe(2)
  })

  it("moves focus to the same column of the next row", () => {
    buildGrid()
    const moved = focusSameColumnNextRow(document.querySelector("#r0c2"))
    expect(moved).toBe(true)
    expect(document.activeElement.id).toBe("r1c2")
  })

  it("returns false on the last row so callers can grow the grid", () => {
    buildGrid()
    expect(focusSameColumnNextRow(document.querySelector("#r1c1"))).toBe(false)
  })

  it("focuses a cell by row element and column index", () => {
    buildGrid()
    const row = document.querySelector("#row-1")
    expect(focusCellAt(row, 1)).toBe(true)
    expect(document.activeElement.id).toBe("r1c1")
  })

  it("clicks the grid's add-line button from any element inside the grid", () => {
    buildGrid()
    let clicks = 0
    document.querySelector('[data-role="add-line"]').addEventListener("click", () => clicks++)
    expect(clickAddLine(document.querySelector("#r1c1"))).toBe(true)
    expect(clicks).toBe(1)
  })

  it("reports when there is no add-line button", () => {
    buildGrid()
    document.querySelector('[data-role="add-line"]').remove()
    expect(clickAddLine(document.querySelector("#r1c1"))).toBe(false)
  })
})
