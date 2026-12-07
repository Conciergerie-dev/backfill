# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.Stripe.PayoutReversal do
  @moduledoc "Authenticated Stripe PayoutReversal mutation codec."

  use Backfill.Provenance.StripePosting.Codec,
    codec: "finance.payout_reversal",
    entity_type: "PayoutReversal",
    identity_field: "payout_reversal_id",
    resource: "payout_reversal"
end
