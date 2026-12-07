// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import {afterEach, beforeEach, describe, expect, it, vi} from "vitest"
import DetailPane from "./detail_pane"

describe("detail pane resizing", () => {
  let hook, pane, handle
  const width = () => document.documentElement.style.getPropertyValue("--detail-pane-width")
  const pointer = (target, type, x = 0) => target.dispatchEvent(new MouseEvent(type, {bubbles: true, clientX: x, button: 0}))

  beforeEach(() => {
    document.body.innerHTML = '<main><section data-expanded="false" data-on-click-away="close"><div data-detail-pane-resizer tabindex="0"></div><input /></section></main><aside id="assistant-host"><textarea /></aside>'
    pane = document.querySelector("section")
    handle = pane.firstElementChild
    Object.defineProperty(pane.parentElement, "clientWidth", {value: 1000})
    pane.getBoundingClientRect = () => ({right: 1000, width: parseFloat(width()) || 600})
    hook = Object.assign(Object.create(DetailPane), {el: pane, liveSocket: {execJS: vi.fn()}})
    hook.mounted()
  })

  afterEach(() => {
    hook.destroyed()
    document.body.innerHTML = ""
    document.documentElement.style.removeProperty("--detail-pane-width")
  })

  it("drags the left edge and clamps to available workspace", () => {
    pointer(handle, "pointerdown", 400)
    pointer(window, "pointermove", 200)
    expect(width()).toBe("800px")
    pointer(window, "pointermove", -200)
    expect(width()).toBe("1000px")
    pointer(window, "pointermove", 990)
    expect(width()).toBe("360px")
    expect(handle.getAttribute("aria-valuenow")).toBe("360")
    pointer(window, "pointerup")
    pointer(window, "pointermove", 100)
    expect(width()).toBe("360px")
  })

  it("supports keyboard resizing and retains width through expansion", () => {
    handle.dispatchEvent(new KeyboardEvent("keydown", {key: "ArrowLeft", bubbles: true}))
    expect(width()).toBe("620px")
    handle.dispatchEvent(new KeyboardEvent("keydown", {key: "ArrowRight", bubbles: true}))
    expect(width()).toBe("600px")
    pane.dataset.expanded = "true"
    hook.updated()
    handle.dispatchEvent(new KeyboardEvent("keydown", {key: "ArrowLeft", bubbles: true}))
    expect(width()).toBe("600px")
    pane.dataset.expanded = "false"
    hook.updated()
    expect(width()).toBe("600px")
  })

  it("preserves chat interactions and cleans up a canceled drag", () => {
    pointer(document.querySelector("textarea"), "pointerdown")
    expect(hook.liveSocket.execJS).not.toHaveBeenCalled()
    pointer(handle, "pointerdown")
    pointer(window, "pointercancel")
    pointer(window, "pointermove", 200)
    expect(width()).toBe("")
  })

  it("removes listeners when the pane closes mid-drag", () => {
    pointer(handle, "pointerdown")
    hook.destroyed()
    pointer(window, "pointermove", 200)
    expect(width()).toBe("")
  })
})
