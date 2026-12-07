// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

/**
 * Stripe Financial Connections Link Hook
 *
 * Handles the Stripe.js integration for linking bank accounts via
 * Stripe Financial Connections.
 *
 * Usage:
 *   <div phx-hook="StripeFcLink" id="stripe-fc-link-launcher"></div>
 *
 * Events:
 *   - fc:start_linking (from server) - Initiates the linking flow
 *   - fc:accounts_linked (to server) - Accounts were successfully linked
 *   - fc:linking_cancelled (to server) - User cancelled the flow
 *   - fc:linking_error (to server) - An error occurred
 */

import {apiOrigin, apiUrl} from "../api_subdomain";

let stripePromise = null;
let linkInProgress = false;

function loadStripe(publishableKey) {
  if (stripePromise) return stripePromise;

  stripePromise = new Promise((resolve, reject) => {
    // Check if Stripe.js is already loaded
    if (window.Stripe) {
      resolve(window.Stripe(publishableKey));
      return;
    }

    // Load Stripe.js
    const script = document.createElement("script");
    script.src = "https://js.stripe.com/v3/";
    script.async = true;
    script.onload = () => {
      if (window.Stripe) {
        resolve(window.Stripe(publishableKey));
      } else {
        reject(new Error("Failed to load Stripe.js"));
      }
    };
    script.onerror = () => reject(new Error("Failed to load Stripe.js script"));
    document.head.appendChild(script);
  });

  return stripePromise;
}

const StripeFcLink = {
  mounted() {
    // Listen for the start linking event from the server
    this.handleEvent("fc:start_linking", async ({ tenant_id, browser_api_token, api_origin }) => {
      if (linkInProgress) return;

      linkInProgress = true;

      try {
        this.browserApiToken = browser_api_token || null;
        this.apiOrigin = api_origin || apiOrigin();
        const tenantId = tenant_id;
        await this.startLinking(tenantId);
      } catch (error) {
        console.error("FC linking error:", error);
        this.pushEvent("fc:linking_error", { error: error.message });
      } finally {
        linkInProgress = false;
      }
    });
  },

  async startLinking(tenantId) {
    // Get CSRF token
    const csrfToken = document
      .querySelector("meta[name='csrf-token']")
      .getAttribute("content");

    const url = this.apiUrl(`/bank_feeds/fc_session?tenant_id=${tenantId}`);

    // Create FC session via our API
    const sessionResponse = await fetch(url, {
      method: "POST",
      credentials: this.fetchCredentials(),
      headers: {
        "Content-Type": "application/json",
        "x-csrf-token": csrfToken,
        ...this.browserApiHeaders(),
      },
    });

    if (!sessionResponse.ok) {
      const error = await sessionResponse.json();
      throw new Error(error.error || "Failed to create FC session");
    }

    const { client_secret, publishable_key } = await sessionResponse.json();

    // Load Stripe.js with the publishable key
    const stripe = await loadStripe(publishable_key);

    // Notify server that session was created
    this.pushEvent("fc:session_created", { client_secret, publishable_key });

    // Open the Financial Connections modal
    const result = await stripe.collectFinancialConnectionsAccounts({
      clientSecret: client_secret,
    });

    if (result.error) {
      if (result.error.type === "validation_error") {
        // User cancelled or closed the modal
        this.pushEvent("fc:linking_cancelled", {});
      } else {
        throw new Error(result.error.message);
      }
      return;
    }

    // Accounts were linked - extract account IDs
    const accountIds = (result.financialConnectionsSession?.accounts || []).map(
      (acc) => acc.id
    );

    if (accountIds.length === 0) {
      this.pushEvent("fc:linking_cancelled", {});
      return;
    }

    // Notify server to create bank account records
    const linkBody = {
      tenant_id: tenantId,
      accounts: accountIds,
    };

    const linkResponse = await fetch(this.apiUrl("/bank_feeds/fc_accounts_linked"), {
      method: "POST",
      credentials: this.fetchCredentials(),
      headers: {
        "Content-Type": "application/json",
        "x-csrf-token": csrfToken,
        ...this.browserApiHeaders(),
      },
      body: JSON.stringify(linkBody),
    });

    if (!linkResponse.ok) {
      const error = await linkResponse.json();
      throw new Error(error.error || "Failed to create bank accounts");
    }

    const linkResult = await linkResponse.json();

    // Notify LiveView of success
    this.pushEvent("fc:accounts_linked", {
      accounts: linkResult.accounts,
      accounts_pending: linkResult.accounts_pending || 0,
    });
  },

  apiUrl(pathOrUrl) {
    return apiUrl(pathOrUrl, this.apiOrigin || apiOrigin());
  },

  fetchCredentials() {
    return this.browserApiToken ? "omit" : "include";
  },

  browserApiHeaders() {
    if (!this.browserApiToken) return {};
    return {"x-backfill-browser-api-token": this.browserApiToken};
  },
};

export default StripeFcLink;
