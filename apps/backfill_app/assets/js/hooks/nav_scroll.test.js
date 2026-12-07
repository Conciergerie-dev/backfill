// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import {afterEach, beforeEach, describe, expect, it, vi} from "vitest"
import NavScroll from "./nav_scroll"

describe("navigation scroll", () => {
  let hook, nav, active

  beforeEach(() => {
    vi.stubGlobal("requestAnimationFrame", callback => callback())
    sessionStorage.clear()
    document.body.innerHTML = '<nav data-nav-scroll-key="company"><a data-active-nav>Reports</a></nav>'
    nav = document.querySelector("nav")
    active = nav.querySelector("a")
    nav.getBoundingClientRect = () => ({top: 0, bottom: 600})
    active.getBoundingClientRect = () => ({top: 560, bottom: 600})
    active.scrollIntoView = vi.fn(() => { nav.scrollTop = 400 })
    hook = Object.assign(Object.create(NavScroll), {el: nav})
  })

  afterEach(() => {
    hook.destroyed()
    vi.unstubAllGlobals()
    document.body.innerHTML = ""
    sessionStorage.clear()
  })

  it("keeps the active page visible when connected navigation adds links above it", () => {
    hook.mounted()
    active.scrollIntoView.mockClear()
    hook.beforeUpdate()
    active.getBoundingClientRect = () => ({top: 680, bottom: 720})
    hook.updated()
    expect(active.scrollIntoView).toHaveBeenCalledWith({block: "nearest"})
    expect(sessionStorage.getItem("nav_scroll:company")).toBe("400")
  })

  it("preserves a user's scroll away from the active page during updates", () => {
    hook.mounted()
    active.scrollIntoView.mockClear()
    nav.scrollTop = 100
    nav.dispatchEvent(new Event("scroll"))
    active.getBoundingClientRect = () => ({top: 800, bottom: 840})
    hook.beforeUpdate()
    hook.updated()
    expect(active.scrollIntoView).not.toHaveBeenCalled()
    expect(sessionStorage.getItem("nav_scroll:company")).toBe("100")
  })

  it("restores saved scroll without moving to the active page", () => {
    sessionStorage.setItem("nav_scroll:company", "200")
    hook.mounted()
    expect(nav.scrollTop).toBe(200)
    expect(active.scrollIntoView).not.toHaveBeenCalled()
  })
})
