# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.Stripe.StripeFee do
  @moduledoc "Authenticated Stripe fee mutation codec."

  use Backfill.Provenance.StripePosting.Codec,
    codec: "finance.stripe_fee",
    entity_type: "StripeFee",
    identity_field: "stripe_fee_id",
    resource: "stripe_fee"
end
