// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import {beforeEach, describe, expect, it} from "vitest"
import {apiOrigin, apiUrl} from "./api_subdomain"

describe("instance API origin", () => {
  beforeEach(() => { document.head.innerHTML = "" })

  it("uses the page origin without inventing an API subdomain", () => {
    expect(apiOrigin()).toBe(window.location.origin)
    expect(apiUrl("/bank_feeds/fc_session")).toBe(`${window.location.origin}/bank_feeds/fc_session`)
  })

  it("uses the server's configured HTTPS origin", () => {
    document.head.innerHTML = '<meta name="backfill-api-origin" content="https://books.example.org/">'
    expect(apiUrl("/v1/accounts")).toBe("https://books.example.org/v1/accounts")
  })
})
