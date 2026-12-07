# Stripe Financial Connections in a self-hosted instance

Stripe Financial Connections requires an operator-owned Stripe account with
Financial Connections access and matching `STRIPE_API_KEY` / `STRIPE_PUBLISHABLE_KEY`.
The browser asks the authenticated `/bank_feeds/fc_session` route on the instance
origin for a session, opens Stripe.js, then submits selected account IDs to
`/bank_feeds/fc_accounts_linked`. Session creation and persistence enforce tenant
and admin access. The app CSP permits the
[Stripe.js origins documented by Stripe](https://docs.stripe.com/security/guide#content-security-policy).

The daily worker runs at 06:00 UTC. Manual refresh also initiates an asynchronous
Stripe refresh and polls completion with bounded follow-up jobs, so a local
instance can refresh transactions without public webhook delivery. Automated
fixtures exercise pending refresh, retries and duplicate delivery; those tests
do not prove a particular bank or Stripe account is eligible.

For a publicly reachable HTTPS instance, register:

```
https://YOUR_HOST/webhooks/stripe/financial_connections
```

Set its signing secret as `STRIPE_PLATFORM_WEBHOOK_SECRET`. Events are delivered
to the operator's platform account. `financial_connections.account.refreshed_transactions`
enqueues a sync; `financial_connections.account.deactivated` and
`financial_connections.account.disconnected` mark the account inactive and
best-effort unsubscribe from refreshes. Invalid signatures are rejected.

For local test-mode development only, Stripe CLI can forward events:

```sh
stripe listen --forward-to localhost:4000/webhooks/stripe/financial_connections
```

Use the CLI's printed secret for that session. CLI forwarding is not the
production delivery contract. Relink and disconnect are available in bank
account settings; remote-provider errors can require retry. Invoice payment
webhooks are separate (`/webhooks/billing`, `STRIPE_BILLING_WEBHOOK_SECRET`).

Before claiming live provider support for the release candidate, complete the
[release qualification matrix](qualification.md)
on localhost and a custom HTTPS origin with authorized provider credentials.
Do not publish account details, raw books, or keys as qualification evidence.
