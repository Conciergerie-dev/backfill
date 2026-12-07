# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

excluded_tags = [:perf]

ex_unit_options =
  case System.get_env("EXUNIT_MAX_CASES") do
    nil -> [exclude: excluded_tags]
    "" -> [exclude: excluded_tags]
    max_cases -> [exclude: excluded_tags, max_cases: String.to_integer(max_cases)]
  end

ExUnit.start(ex_unit_options)
Ecto.Adapters.SQL.Sandbox.mode(Backfill.Repo, :manual)

Mox.defmock(Backfill.Stripe.SignatureMock, for: Backfill.Stripe.Signature.Behaviour)
