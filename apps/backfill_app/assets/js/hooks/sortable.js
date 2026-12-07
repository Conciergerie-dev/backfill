// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

// Sortable hook for drag-and-drop reordering
// Uses native HTML5 drag and drop API

const Sortable = {
  mounted() {
    this.draggedItem = null
    this.draggedIndex = null

    this.el.addEventListener("dragstart", this.handleDragStart.bind(this))
    this.el.addEventListener("dragend", this.handleDragEnd.bind(this))
    this.el.addEventListener("dragover", this.handleDragOver.bind(this))
    this.el.addEventListener("dragenter", this.handleDragEnter.bind(this))
    this.el.addEventListener("dragleave", this.handleDragLeave.bind(this))
    this.el.addEventListener("drop", this.handleDrop.bind(this))
  },

  destroyed() {
    this.el.removeEventListener("dragstart", this.handleDragStart)
    this.el.removeEventListener("dragend", this.handleDragEnd)
    this.el.removeEventListener("dragover", this.handleDragOver)
    this.el.removeEventListener("dragenter", this.handleDragEnter)
    this.el.removeEventListener("dragleave", this.handleDragLeave)
    this.el.removeEventListener("drop", this.handleDrop)
  },

  getItems() {
    return Array.from(this.el.querySelectorAll("[data-sortable-item]"))
  },

  getItemIndex(item) {
    return this.getItems().indexOf(item)
  },

  findDraggableParent(element) {
    let current = element
    while (current && current !== this.el) {
      if (current.hasAttribute("data-sortable-item")) {
        return current
      }
      current = current.parentElement
    }
    return null
  },

  handleDragStart(e) {
    const item = this.findDraggableParent(e.target)
    if (!item) return

    this.draggedItem = item
    this.draggedIndex = this.getItemIndex(item)

    // Add visual feedback
    item.classList.add("opacity-50", "bg-base-200")

    e.dataTransfer.effectAllowed = "move"
    e.dataTransfer.setData("text/plain", this.draggedIndex.toString())
  },

  handleDragEnd(e) {
    const item = this.findDraggableParent(e.target)
    if (item) {
      item.classList.remove("opacity-50", "bg-base-200")
    }

    // Remove all drag-over indicators
    this.getItems().forEach(item => {
      item.classList.remove("border-t-2", "border-b-2", "border-primary")
    })

    this.draggedItem = null
    this.draggedIndex = null
  },

  handleDragOver(e) {
    e.preventDefault()
    e.dataTransfer.dropEffect = "move"
  },

  handleDragEnter(e) {
    const item = this.findDraggableParent(e.target)
    if (!item || item === this.draggedItem) return

    e.preventDefault()

    // Remove indicators from all items
    this.getItems().forEach(i => {
      i.classList.remove("border-t-2", "border-b-2", "border-primary")
    })

    // Add indicator to current item
    const rect = item.getBoundingClientRect()
    const midpoint = rect.top + rect.height / 2

    if (e.clientY < midpoint) {
      item.classList.add("border-t-2", "border-primary")
    } else {
      item.classList.add("border-b-2", "border-primary")
    }
  },

  handleDragLeave(e) {
    // Only remove if leaving the item entirely
    const item = this.findDraggableParent(e.target)
    const relatedItem = this.findDraggableParent(e.relatedTarget)

    if (item && item !== relatedItem) {
      item.classList.remove("border-t-2", "border-b-2", "border-primary")
    }
  },

  handleDrop(e) {
    e.preventDefault()

    const item = this.findDraggableParent(e.target)
    if (!item || !this.draggedItem || item === this.draggedItem) return

    const fromIndex = this.draggedIndex
    let toIndex = this.getItemIndex(item)

    // Determine if dropping above or below
    const rect = item.getBoundingClientRect()
    const midpoint = rect.top + rect.height / 2

    if (e.clientY > midpoint && toIndex > fromIndex) {
      // Dropping below and moving down - toIndex is correct
    } else if (e.clientY < midpoint && toIndex < fromIndex) {
      // Dropping above and moving up - toIndex is correct
    } else if (e.clientY > midpoint) {
      // Dropping below and moving up - increment toIndex
      toIndex++
    }
    // Dropping above and moving down - toIndex is correct

    // Remove indicators
    item.classList.remove("border-t-2", "border-b-2", "border-primary")

    // Notify LiveView of the reorder
    if (fromIndex !== toIndex) {
      this.pushEvent("reorder_lines", { from: fromIndex, to: toIndex })
    }
  }
}

export default Sortable
