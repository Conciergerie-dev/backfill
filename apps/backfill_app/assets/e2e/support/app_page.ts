// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import { expect, type Page, type TestInfo } from "@playwright/test";
import { readFileSync } from "node:fs";

export interface BrowserManifest {
  baseUrl: string;
  userId: string;
  tenantId: string;
  tenantSlug: string;
  invoiceId: string;
  expenseId: string;
  bankAccountId: string;
  bankTransactionId: string;
  expenseAccountName: string;
  quarantineRecordId: string;
  quarantineRecord: Record<string, unknown>;
  quarantineTaskId: string;
  quarantineTask: Record<string, unknown>;
  quarantinePayload: Record<string, unknown>;
  scenarioId: string;
  scenarioHash: string;
}

export interface BrowserObservation {
  type: "console" | "pageerror" | "requestfailed" | "server";
  message: string;
  url?: string;
}

export function loadManifest(): BrowserManifest {
  const path = process.env.BACKFILL_BROWSER_MANIFEST;
  if (!path) throw new Error("BACKFILL_BROWSER_MANIFEST is required");
  return JSON.parse(readFileSync(path, "utf8")) as BrowserManifest;
}

export class AppPage {
  readonly observations: BrowserObservation[] = [];

  constructor(
    readonly page: Page,
    readonly manifest: BrowserManifest,
  ) {
    page.on("console", (message) => {
      if (message.type() === "error") {
        this.observations.push({ type: "console", message: message.text() });
      }
    });
    page.on("pageerror", (error) => {
      this.observations.push({ type: "pageerror", message: error.message });
    });
    page.on("requestfailed", (request) => {
      if (request.url().startsWith(this.manifest.baseUrl)) {
        this.observations.push({
          type: "requestfailed",
          message: request.failure()?.errorText || "request failed",
          url: request.url(),
        });
      }
    });
    page.on("response", (response) => {
      if (response.url().startsWith(this.manifest.baseUrl) && response.status() >= 500) {
        this.observations.push({
          type: "server",
          message: `HTTP ${response.status()}`,
          url: response.url(),
        });
      }
    });
  }

  async authenticate(returnTo = "/dashboard") {
    const params = new URLSearchParams({
      user_id: this.manifest.userId,
      tenant_id: this.manifest.tenantId,
      return_to: returnTo,
    });

    await this.page.goto(`/__test__/session?${params.toString()}`);
    await this.page.waitForLoadState("domcontentloaded");
    await expect(this.page.locator("main")).toBeVisible();
    await this.waitForLiveView();
  }

  async visit(path: string) {
    await this.page.goto(path);
    await this.page.waitForLoadState("domcontentloaded");
    await expect(this.page.locator("main")).toBeVisible();
    await this.waitForLiveView();
  }

  async assertClean(testInfo: TestInfo) {
    await testInfo.attach("browser-observations", {
      body: Buffer.from(JSON.stringify(this.observations, null, 2)),
      contentType: "application/json",
    });
    expect(this.observations, JSON.stringify(this.observations, null, 2)).toEqual([]);
  }

  private async waitForLiveView() {
    const liveRoot = this.page.locator("[data-phx-main]");
    if ((await liveRoot.count()) > 0) {
      await expect(liveRoot).toHaveClass(/\bphx-connected\b/);
    }
  }
}
