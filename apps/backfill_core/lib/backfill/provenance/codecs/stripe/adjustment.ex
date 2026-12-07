# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.Stripe.Adjustment do
  @moduledoc "Authenticated Stripe Adjustment mutation codec."

  use Backfill.Provenance.StripePosting.Codec,
    codec: "finance.adjustment",
    entity_type: "Adjustment",
    identity_field: "adjustment_id",
    resource: "adjustment"
end
