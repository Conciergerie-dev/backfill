// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

// Shared spreadsheet-style focus navigation for the line-items grid.
//
// The grid is a flex construction: each row is a `[data-sortable-item]` whose
// direct children are the row-number cell, the data cells, hidden inputs, and
// the actions cell. Column position is therefore the index of a cell among
// its row's children, which is stable across rows.

const FOCUSABLE = "input:not([type=hidden]):not([disabled]), select:not([disabled]), textarea:not([disabled])"

export function gridRoot(el) {
  return el.closest("[data-line-items-grid]")
}

// The direct child of `row` that contains `el` (the cell wrapper).
function cellOf(row, el) {
  let node = el
  while (node.parentElement && node.parentElement !== row) {
    node = node.parentElement
  }
  return node.parentElement === row ? node : null
}

export function columnIndexOf(el) {
  const row = el.closest("[data-sortable-item]")
  if (!row) return null
  const cell = cellOf(row, el)
  if (!cell) return null
  return Array.prototype.indexOf.call(row.children, cell)
}

export function focusCellAt(row, colIdx) {
  const cell = row && row.children[colIdx]
  const target = cell && cell.querySelector(FOCUSABLE)
  if (!target) return false
  target.focus()
  if (typeof target.select === "function") target.select()
  return true
}

// Move focus to the same column in the next row. Returns false when there is
// no next row (caller decides whether to grow the grid).
export function focusSameColumnNextRow(el) {
  const row = el.closest("[data-sortable-item]")
  if (!row) return false
  const colIdx = columnIndexOf(el)
  if (colIdx === null) return false

  let next = row.nextElementSibling
  while (next && !next.hasAttribute("data-sortable-item")) {
    next = next.nextElementSibling
  }
  return next ? focusCellAt(next, colIdx) : false
}

// Click the grid's "Add line" button, if present. Returns true when clicked.
export function clickAddLine(el) {
  const root = gridRoot(el)
  const button = root && root.querySelector('[data-role="add-line"]')
  if (!button) return false
  button.click()
  return true
}

// Fallback: focus the next visible focusable input inside the grid,
// document order (used when column-wise navigation has nowhere to go).
export function focusNextCell(el) {
  const scope = gridRoot(el) || document
  const focusables = Array.from(scope.querySelectorAll(FOCUSABLE))
  const idx = focusables.indexOf(el)
  if (idx === -1) return false
  for (let i = idx + 1; i < focusables.length; i++) {
    if (focusables[i].offsetParent !== null) {
      focusables[i].focus()
      if (typeof focusables[i].select === "function") focusables[i].select()
      return true
    }
  }
  return false
}
