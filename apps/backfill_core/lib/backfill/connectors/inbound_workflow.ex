# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.InboundWorkflow do
  @moduledoc """
  Behaviour for inbound workflows (e.g., ingesting an invoice, processing a claim).
  Workflows consist of a sequence of steps executed by the `Backfill.Inbound.WorkflowRunner`.
  """

  @type step_name :: atom()
  @type step_definition :: step_name() | {step_name(), keyword()}
  @type payload :: map()
  @type context :: map()
  @type result :: {:ok, context()} | {:error, term()} | {:retry, term()} | {:quarantine, term()}

  @doc """
  Returns the unique name of this workflow (e.g., "stripe.invoice_paid").
  Used for telemetry and logging.
  """
  @callback workflow_name() :: String.t()

  @doc """
  Returns the ordered list of steps to execute.
  Steps can be atoms (e.g., `:verify_signature`) or tuples with options (e.g., `{:fetch_api, cache_ttl: 300}`).
  """
  @callback steps() :: [step_definition()]

  @doc """
  Executes a single step of the workflow.
  """
  @callback handle_step(step_name(), payload(), context()) :: result()
end
