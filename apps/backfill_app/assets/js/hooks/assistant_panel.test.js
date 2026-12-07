// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import {afterEach, describe, expect, it, vi} from "vitest"
import {AssistantContext, AssistantPanel} from "./assistant_panel"

afterEach(() => { document.body.innerHTML = ""; document.documentElement.classList.remove("assistant-open") })

describe("assistant page context", () => {
  it("publishes payment selection changes and clears context when its pane closes", () => {
    document.body.innerHTML = '<div data-type="payment" data-id="payment-one"></div>'
    const contexts = []
    const listener = event => contexts.push(event.detail)
    window.addEventListener("assistant:context", listener)
    const hook = Object.assign(Object.create(AssistantContext), {el: document.querySelector("div"), pushEvent: vi.fn()})
    hook.mounted()
    hook.el.dataset.id = "payment-two"
    hook.updated()
    hook.el.dataset.id = ""
    hook.updated()
    expect(contexts).toEqual([
      {type: "payment", id: "payment-one"},
      {type: "payment", id: "payment-two"},
      {type: "payment", id: ""}
    ])
    hook.destroyed()
    window.removeEventListener("assistant:context", listener)
  })

  it("only applies a suggestion to the original transaction", () => {
    document.body.innerHTML = '<div data-type="bank_transaction" data-id="current"></div>'
    const hook = Object.assign(Object.create(AssistantContext), {el: document.querySelector("div"), pushEvent: vi.fn()})
    hook.mounted()
    window.dispatchEvent(new CustomEvent("assistant:category", {detail: {transaction_id: "previous", account_id: "a"}}))
    expect(hook.pushEvent).not.toHaveBeenCalled()
    window.dispatchEvent(new CustomEvent("assistant:category", {detail: {transaction_id: "current", account_id: "a"}}))
    expect(hook.pushEvent).toHaveBeenCalledWith("assistant_category", {transaction_id: "current", account_id: "a"})
    hook.destroyed()
  })
  it("clears context when leaving a record", () => {
    document.body.innerHTML = '<div data-type="bank_transaction" data-id="current"></div>'
    const contexts = []
    const listener = event => contexts.push(event.detail)
    window.addEventListener("assistant:context", listener)
    const hook = Object.assign(Object.create(AssistantContext), {el: document.querySelector("div"), pushEvent: vi.fn()})
    hook.mounted()
    hook.destroyed()
    window.removeEventListener("assistant:context", listener)
    expect(contexts).toEqual([{type: "bank_transaction", id: "current"}, {}])
  })
})

describe("assistant panel", () => {
  it("restores reading position after a record-context DOM patch without navigation", () => {
    document.body.innerHTML = '<div id="host" data-open="false"><div id="assistant-scroll"></div></div>'
    const scroll = document.querySelector("#assistant-scroll")
    Object.defineProperties(scroll, {
      scrollHeight: {value: 4000, configurable: true},
      clientHeight: {value: 500, configurable: true},
      scrollTop: {value: 1440, writable: true}
    })
    const hook = Object.assign(Object.create(AssistantPanel), {el: document.querySelector("#host"), pushEvent: vi.fn(), handleEvent: vi.fn()})
    hook.mounted()
    hook.beforeUpdate()
    // The context banner patch moves the keyed scroll container in the DOM.
    scroll.scrollTop = 0
    hook.updated()
    expect(scroll.scrollTop).toBe(1440)
    hook.destroyed()
  })
  it("sends on Enter and preserves Shift+Enter for a new line", () => {
    document.body.innerHTML = '<div id="host" data-open="false"><form><textarea id="assistant-input"></textarea></form></div>'
    const hook = Object.assign(Object.create(AssistantPanel), {el: document.querySelector("#host"), pushEvent: vi.fn(), handleEvent: vi.fn()})
    const submit = vi.spyOn(document.querySelector("form"), "requestSubmit").mockImplementation(() => {})
    hook.mounted()
    document.querySelector("textarea").dispatchEvent(new KeyboardEvent("keydown", {key: "Enter", bubbles: true}))
    expect(submit).toHaveBeenCalledTimes(1)
    document.querySelector("textarea").dispatchEvent(new KeyboardEvent("keydown", {key: "Enter", shiftKey: true, bubbles: true}))
    expect(submit).toHaveBeenCalledTimes(1)
    hook.destroyed()
  })
  it.each(["redirect", "patch"])("keeps the conversation scroll position across %s navigation and reopening", kind => {
    const frames = new Map()
    let frameId = 0
    vi.stubGlobal("requestAnimationFrame", vi.fn(callback => { frames.set(++frameId, callback); return frameId }))
    vi.stubGlobal("cancelAnimationFrame", vi.fn(id => frames.delete(id)))
    const flushFrames = () => { const pending = [...frames.values()]; frames.clear(); pending.forEach(callback => callback()) }
    const navigation = phase => window.dispatchEvent(new CustomEvent(`phx:page-loading-${phase}`, {detail: {kind}}))
    document.body.innerHTML = '<div id="host" data-open="false"><div id="assistant-scroll"></div></div>'
    const scroll = document.querySelector("#assistant-scroll")
    const layout = (scrollHeight, clientHeight) => Object.defineProperties(scroll, {
      scrollHeight: {value: scrollHeight, configurable: true},
      clientHeight: {value: clientHeight, configurable: true}
    })
    Object.defineProperty(scroll, "scrollTop", {value: 0, writable: true})
    layout(2000, 500)
    const hook = Object.assign(Object.create(AssistantPanel), {el: document.querySelector("#host"), pushEvent: vi.fn(), handleEvent: vi.fn()})
    hook.mounted()

    scroll.scrollTop = 300
    scroll.dispatchEvent(new Event("scroll"))
    // Capture the actual position even if its scroll event has not fired yet.
    scroll.scrollTop = 320
    navigation("start")
    // Re-parenting can report a zero offset while the panel still has layout.
    scroll.scrollTop = 0
    scroll.dispatchEvent(new Event("scroll"))
    navigation("stop")
    // LiveView completes its DOM patch after the stop event.
    hook.updated()
    scroll.scrollTop = 0
    scroll.dispatchEvent(new Event("scroll"))
    flushFrames()
    expect(scroll.scrollTop).toBe(320)

    // Scroll events while the panel is hidden have no layout and are ignored.
    layout(0, 0)
    scroll.scrollTop = 0
    scroll.dispatchEvent(new Event("scroll"))
    layout(2000, 500)
    hook.el.dataset.open = "true"
    hook.updated()
    expect(scroll.scrollTop).toBe(320)

    // A reader at the latest message stays there as new messages arrive.
    scroll.scrollTop = 1500
    scroll.dispatchEvent(new Event("scroll"))
    navigation("start")
    layout(2600, 500)
    scroll.scrollTop = 0
    navigation("stop")
    scroll.dispatchEvent(new Event("scroll"))
    flushFrames()
    expect(scroll.scrollTop).toBe(2600)

    navigation("start")
    navigation("stop")
    hook.destroyed()
    flushFrames()
    scroll.scrollTop = 0
    window.dispatchEvent(new Event("phx:page-loading-stop"))
    expect(scroll.scrollTop).toBe(0)
    vi.unstubAllGlobals()
  })
  it("opens from the icon event and cleans up its listeners", () => {
    document.body.innerHTML = '<div id="host" data-open="false"></div>'
    const hook = Object.assign(Object.create(AssistantPanel), {el: document.querySelector("div"), pushEvent: vi.fn(), handleEvent: vi.fn()})
    hook.mounted()
    window.dispatchEvent(new Event("assistant:open"))
    expect(hook.pushEvent).toHaveBeenCalledWith("open", {})
    hook.destroyed()
    hook.pushEvent.mockClear()
    window.dispatchEvent(new Event("assistant:open"))
    expect(hook.pushEvent).not.toHaveBeenCalled()
  })
})
