# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Currency.ClassifyHistory do
  @shortdoc "Classifies one tenant's historical journal currency"
  @moduledoc """
  Plans or classifies historical journal currency without synthesizing an exchange
  rate. Run `--plan` first and retain its digest. If the plan reports attestable
  history, applying it requires an exact count, digest, currency, and evidence
  reference.

      mix backfill.currency.classify_history --tenant-id TENANT_UUID --plan

      mix backfill.currency.classify_history --tenant-id TENANT_UUID \
        --attested-currency USD \
        --expected-attestable-count 65 \
        --expected-plan-digest sha256:... \
        --attestation-ref operator:bookkeeper:usd-only-books

  An apply with no attestable rows still requires `--expected-plan-digest`.
  """
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Ledger.CurrencyHistory
  alias Backfill.LedgerCI.CanonicalJSON

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, remaining, invalid} =
      OptionParser.parse(args,
        strict: [
          tenant_id: :string,
          plan: :boolean,
          attested_currency: :string,
          expected_attestable_count: :integer,
          expected_plan_digest: :string,
          attestation_ref: :string
        ],
        aliases: [t: :tenant_id]
      )

    tenant_id = opts[:tenant_id]

    if invalid != [] or remaining != [] or is_nil(tenant_id) or
         not match?({:ok, _}, Ecto.UUID.cast(tenant_id)) do
      Mix.raise("expected --tenant-id with a valid tenant UUID")
    end

    result =
      if opts[:plan] do
        CurrencyHistory.plan_tenant!(tenant_id)
      else
        expected_plan_digest =
          opts[:expected_plan_digest] || Mix.raise("expected --expected-plan-digest from --plan")

        classification_opts =
          if opts[:attested_currency] do
            [
              attested_currency: opts[:attested_currency],
              expected_attestable_count: opts[:expected_attestable_count],
              attestation_ref: opts[:attestation_ref]
            ]
          else
            []
          end

        CurrencyHistory.classify_tenant!(
          tenant_id,
          [expected_plan_digest: expected_plan_digest] ++ classification_opts
        )
      end

    Mix.shell().info(CanonicalJSON.encode!(result))
  end
end
