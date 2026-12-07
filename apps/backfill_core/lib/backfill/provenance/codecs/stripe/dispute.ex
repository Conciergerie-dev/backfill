# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.Stripe.Dispute do
  @moduledoc "Authenticated Stripe Dispute mutation codec."

  use Backfill.Provenance.StripePosting.Codec,
    codec: "finance.dispute",
    entity_type: "Dispute",
    identity_field: "dispute_id",
    resource: "dispute"
end
