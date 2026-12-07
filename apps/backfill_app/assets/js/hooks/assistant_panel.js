// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

export const AssistantPanel = {
  mounted() {
    this.openChat = () => this.pushEvent("open", {})
    this.keydown = event => {
      if (event.key === "Enter" && !event.shiftKey && !event.isComposing && event.target.id === "assistant-input") {
        event.preventDefault()
        event.target.closest("form")?.requestSubmit()
      }
      if (event.key === "Tab" && this.el.dataset.open === "true" && window.matchMedia?.("(max-width: 639px)").matches) {
        const controls = [...this.el.querySelectorAll("button, select, textarea, input, a[href]")].filter(el => !el.disabled && el.offsetParent !== null)
        const first = controls[0], last = controls[controls.length - 1]
        if (event.shiftKey && document.activeElement === first) { event.preventDefault(); last?.focus() }
        if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first?.focus() }
      }
      if (event.key === "Escape" && this.el.dataset.open === "true") this.pushEvent("close", {})
    }
    this.resize = event => {
      if (!event.target.closest(".assistant-resizer")) return
      if (event.type === "keydown" && !["ArrowLeft", "ArrowRight"].includes(event.key)) return
      event.preventDefault()
      const setWidth = width => document.documentElement.style.setProperty("--assistant-width", `${Math.max(360, Math.min(width, 720, window.innerWidth - 48))}px`)
      if (event.type === "keydown") {
        const width = this.el.querySelector("#assistant-panel").getBoundingClientRect().width
        setWidth(width + (event.key === "ArrowLeft" ? 20 : -20))
        return
      }
      this.resizeMove = e => setWidth(window.innerWidth - e.clientX)
      this.resizeEnd = () => {
        window.removeEventListener("pointermove", this.resizeMove)
        window.removeEventListener("pointerup", this.resizeEnd)
      }
      window.addEventListener("pointermove", this.resizeMove)
      window.addEventListener("pointerup", this.resizeEnd, {once: true})
    }
    this.el.addEventListener("pointerdown", this.resize)
    this.el.addEventListener("keydown", this.resize)
    this.context = event => this.pushEvent("context", event.detail || {})
    this.paste = event => {
      if (this.el.dataset.open !== "true" || !this.el.contains(event.target)) return
      const files = [...(event.clipboardData?.files || [])].filter(file => file.type.startsWith("image/"))
      if (files.length) { event.preventDefault(); this.upload("attachment", files) }
    }
    // LiveView re-parents sticky views during live navigation, and detaching the panel
    // resets its scroll offset. Track the position and restore it once the page swaps.
    this.trackScroll = event => {
      const scroll = event.target
      if (this.navigating || scroll.id !== "assistant-scroll" || scroll.clientHeight === 0) return
      this.scrollState = {top: scroll.scrollTop, pinned: scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 200}
    }
    this.restoreScroll = () => {
      const scroll = this.el.querySelector("#assistant-scroll")
      if (scroll && this.scrollState) scroll.scrollTop = this.scrollState.pinned ? scroll.scrollHeight : this.scrollState.top
    }
    this.navigationStart = event => {
      if (!["redirect", "patch"].includes(event.detail?.kind)) return
      cancelAnimationFrame(this.scrollFrame)
      const scroll = this.el.querySelector("#assistant-scroll")
      if (scroll) this.trackScroll({target: scroll})
      this.navigating = true
    }
    this.navigationStop = event => {
      if (!["redirect", "patch"].includes(event.detail?.kind) || !this.navigating) return
      cancelAnimationFrame(this.scrollFrame)
      // page-loading-stop runs before replaceMain's onDone DOM patch. Wait until
      // that patch finishes, ignoring scroll resets while the sticky view moves.
      this.scrollFrame = requestAnimationFrame(() => {
        this.restoreScroll()
        this.navigating = false
      })
    }
    this.el.addEventListener("scroll", this.trackScroll, true)
    window.addEventListener("phx:page-loading-start", this.navigationStart)
    window.addEventListener("phx:page-loading-stop", this.navigationStop)
    window.addEventListener("assistant:open", this.openChat)
    window.addEventListener("assistant:context", this.context)
    window.addEventListener("keydown", this.keydown)
    this.el.addEventListener("paste", this.paste)
    this.handleEvent("assistant-category", payload => window.dispatchEvent(new CustomEvent("assistant:category", {detail: payload})))
    this.updateLayout()
  },
  beforeUpdate() {
    const scroll = this.el.querySelector("#assistant-scroll")
    if (scroll) this.trackScroll({target: scroll})
  },
  updated() {
    this.updateLayout()
    this.restoreScroll()
  },
  updateLayout() {
    const open = this.el.dataset.open === "true"
    document.documentElement.classList.toggle("assistant-open", open)
    if (open && !this.wasOpen) {
      this.restoreScroll()
      requestAnimationFrame(() => this.el.querySelector("#assistant-input")?.focus({preventScroll: true}))
      const context = document.querySelector("[data-assistant-context]")
      if (context) this.pushEvent("context", {type: context.dataset.type, id: context.dataset.id})
    }
    if (!open && this.wasOpen) document.querySelector("#assistant-launcher")?.focus()
    this.wasOpen = open
    const scroll = this.el.querySelector("#assistant-scroll")
    if (!this.navigating && scroll && scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 200) scroll.scrollTop = scroll.scrollHeight
  },
  destroyed() {
    cancelAnimationFrame(this.scrollFrame)
    window.removeEventListener("phx:page-loading-start", this.navigationStart)
    window.removeEventListener("phx:page-loading-stop", this.navigationStop)
    window.removeEventListener("assistant:open", this.openChat)
    window.removeEventListener("assistant:context", this.context)
    window.removeEventListener("keydown", this.keydown)
    this.el.removeEventListener("scroll", this.trackScroll, true)
    this.el.removeEventListener("paste", this.paste)
    this.el.removeEventListener("pointerdown", this.resize)
    this.el.removeEventListener("keydown", this.resize)
    this.resizeEnd?.()
    document.documentElement.classList.remove("assistant-open")
  }
}

export const AssistantContext = {
  mounted() {
    this.publish = () => window.dispatchEvent(new CustomEvent("assistant:context", {detail: {type: this.el.dataset.type, id: this.el.dataset.id}}))
    this.category = event => {
      if (event.detail.transaction_id === this.el.dataset.id) this.pushEvent("assistant_category", event.detail)
    }
    window.addEventListener("assistant:category", this.category)
    this.publish()
  },
  updated() { this.publish() },
  destroyed() {
    window.removeEventListener("assistant:category", this.category)
    window.dispatchEvent(new CustomEvent("assistant:context", {detail: {}}))
  }
}
