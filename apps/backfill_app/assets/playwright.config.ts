// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import { defineConfig } from "@playwright/test";

export default defineConfig({
  testDir: "./e2e",
  outputDir: process.env.BACKFILL_BROWSER_ARTIFACTS || "../../../tmp/browser-evidence/artifacts",
  timeout: 45_000,
  expect: { timeout: 10_000 },
  fullyParallel: false,
  forbidOnly: Boolean(process.env.CI),
  retries: 0,
  reporter: [
    ["line"],
    [
      "html",
      {
        outputFolder:
          process.env.BACKFILL_BROWSER_REPORT || "../../../tmp/browser-evidence/report",
        open: "never",
      },
    ],
  ],
  use: {
    baseURL: process.env.BACKFILL_APP_URL || "http://localhost:4002",
    browserName: "chromium",
    timezoneId: "UTC",
    locale: "en-US",
    colorScheme: "light",
    trace: "retain-on-failure",
    screenshot: "only-on-failure",
    video: "retain-on-failure",
  },
});
