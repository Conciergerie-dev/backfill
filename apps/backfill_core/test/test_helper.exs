# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

# Fork: tests that create database roles need a role allowed to; Jarvis's Mark sandbox
# connects as one that is not (CREATEROLE would let it leave the sandbox).
%{rows: [[can_create_roles?]]} =
  Backfill.Repo.query!(
    "SELECT rolsuper OR rolcreaterole FROM pg_roles WHERE rolname = current_user"
  )

excluded_tags = if can_create_roles?, do: [:perf], else: [:perf, :creates_roles]

# Fork: half of the cores by default, so a test run leaves room for the rest of the machine.
# BACKFILL_TEST_SCHEDULERS=<n> sets the count; 0 gives every core back.
schedulers =
  case Integer.parse(System.get_env("BACKFILL_TEST_SCHEDULERS", "")) do
    {0, ""} -> System.schedulers()
    {n, ""} when n > 0 -> min(n, System.schedulers())
    _default -> max(1, div(System.schedulers(), 2))
  end

:erlang.system_flag(:schedulers_online, schedulers)

ex_unit_options =
  case System.get_env("EXUNIT_MAX_CASES") do
    nil -> [exclude: excluded_tags]
    "" -> [exclude: excluded_tags]
    max_cases -> [exclude: excluded_tags, max_cases: String.to_integer(max_cases)]
  end

ExUnit.start(ex_unit_options)
Ecto.Adapters.SQL.Sandbox.mode(Backfill.Repo, :manual)

Mox.defmock(Backfill.Stripe.SignatureMock, for: Backfill.Stripe.Signature.Behaviour)
