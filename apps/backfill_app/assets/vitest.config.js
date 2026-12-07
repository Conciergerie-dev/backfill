// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

const {defineConfig} = require("vitest/config")

module.exports = defineConfig({
  test: {
    environment: "jsdom",
    include: ["js/**/*.test.js"]
  }
})
