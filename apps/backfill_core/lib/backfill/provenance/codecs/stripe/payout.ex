# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.Stripe.Payout do
  @moduledoc "Authenticated Stripe Payout mutation codec."

  use Backfill.Provenance.StripePosting.Codec,
    codec: "finance.payout",
    entity_type: "Payout",
    identity_field: "payout_id",
    resource: "payout"
end
