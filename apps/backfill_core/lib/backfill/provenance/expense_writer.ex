# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ExpenseWriter do
  @moduledoc """
  Compatibility facade for the registered Expense occurrence writer.
  """

  alias Backfill.Provenance.{
    GlMutationRegistry,
    MutationContext,
    MutationEventContext,
    ResourceWriter
  }

  @doc "Persists one trusted Expense event through the shared resource writer."
  def persist(
        tenant,
        canonical,
        payload_map,
        %MutationContext{} = context,
        %MutationEventContext{} = event,
        opts \\ []
      ) do
    with {:ok, spec} <- GlMutationRegistry.fetch_provenance_spec(:expense) do
      spec.writer().persist(spec, tenant, canonical, payload_map, context, event, opts)
    end
  end

  @doc "Finalizes one open Expense mutation group."
  def finalize_group(%MutationContext{} = context, status) do
    ResourceWriter.finalize_group(context, status)
  end
end
