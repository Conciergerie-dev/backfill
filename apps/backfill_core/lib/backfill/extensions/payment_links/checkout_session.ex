# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Extensions.PaymentLinks.CheckoutSession do
  @moduledoc "Persisted authority for one hosted Stripe Checkout Session and its signed terminal delivery."

  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "payment_link_checkout_sessions" do
    field(:tenant_id, :binary_id)
    field(:extension_data_id, :binary_id)
    field(:invoice_id, :binary_id)
    field(:invoice_version_id, :binary_id)
    field(:invoice_content_hash, :string)
    field(:provider, :string, default: "stripe")
    field(:checkout_session_id, :string)
    field(:checkout_url, :string)
    field(:stripe_payment_link_id, :string)
    field(:expected_amount_minor, :integer)
    field(:currency, :string)
    field(:status, :string)
    field(:payment_intent_id, :string)
    field(:delivery_event_id, :string)
    field(:delivery_event_type, :string)
    field(:delivery_api_version, :string)
    field(:signature_timestamp, :integer)
    field(:raw_body_digest, :string)
    field(:delivery_received_at, :utc_datetime_usec)
    field(:executor_id, :string)
    field(:executor_version, :string)
    field(:executor_digest, :string)
    field(:delivery_executor_id, :string)
    field(:delivery_executor_version, :string)
    field(:delivery_executor_digest, :string)
    field(:payment_id, :binary_id)
    field(:payment_version_id, :binary_id)
    field(:payment_content_hash, :string)
    field(:payment_root_digest, :string)
    field(:mutation_group_id, :binary_id)
    field(:mutation_id, :binary_id)
    field(:result_version_id, :binary_id)
    field(:terminal_effect, :map)
    field(:terminal_at, :utc_datetime_usec)

    timestamps(type: :utc_datetime_usec)
  end
end
