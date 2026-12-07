// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

export function apiOrigin() {
  const configured = document
    .querySelector("meta[name='backfill-api-origin']")
    ?.getAttribute("content")

  if (configured) return configured.replace(/\/$/, "")

  return window.location.origin
}

export function apiUrl(pathOrUrl, origin = apiOrigin()) {
  return new URL(pathOrUrl, origin).toString()
}
