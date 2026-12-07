# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.Tombstone do
  @moduledoc """
  Creates a tombstone canonical version for a document and runs the policy
  engine to reverse any active journal entries.

  Registered GL resources reject this generic fallback. Their semantic
  tombstones are written atomically by `Backfill.Provenance.ResourceWriter`.
  The helper remains available for non-GL documents and an exact non-production
  LedgerCI scenario context.
  """

  require Logger

  alias Ash.Changeset
  alias Backfill.Policies.Engine
  alias Backfill.Provenance.GlMutationRegistry
  alias Backfill.Resources.CanonicalVersion

  @doc """
  Creates a tombstone version and reverses active journal entries for a document.

  Returns `{:ok, version}` or `{:error, reason}`.
  """
  def create_and_reverse(
        document_id,
        document_type,
        tenant_id,
        reason \\ "Document voided",
        opts \\ []
      ) do
    with :ok <- authorize_fallback(document_type, tenant_id, opts),
         {:ok, version} <-
           CanonicalVersion
           |> Changeset.for_create(:create_tombstone, %{
             document_id: document_id,
             document_type: document_type,
             tenant_id: tenant_id,
             reason: reason
           })
           |> Ash.create(create_opts(tenant_id, Keyword.get(opts, :actor))),
         {:ok, _results} <- Engine.run_for_canonical(version) do
      Logger.info("Created tombstone version",
        document_id: document_id,
        document_type: document_type,
        version_id: version.id,
        reason: reason
      )

      {:ok, version}
    else
      {:error, reason} ->
        Logger.error("Failed to create or reverse tombstone",
          document_id: document_id,
          document_type: document_type,
          reason: inspect(reason)
        )

        {:error, reason}
    end
  end

  defp authorize_fallback(document_type, tenant_id, opts) do
    registered_gl? =
      Enum.any?(GlMutationRegistry.resources(), &(document_type in &1.document_types))

    case {registered_gl?, Keyword.get(opts, :scenario_run_context)} do
      {false, _context} ->
        :ok

      {true, context} ->
        authorize_scenario_fallback(tenant_id, context)
    end
  end

  if Application.compile_env(:backfill_core, :environment) == :test do
    defp authorize_scenario_fallback(
           tenant_id,
           %Backfill.Testing.RunContext{tenant: %{id: tenant_id}, run_id: run_id}
         )
         when is_binary(run_id) do
      case Ecto.UUID.cast(run_id) do
        {:ok, _run_id} -> :ok
        :error -> {:error, :authenticated_gl_tombstone_context_required}
      end
    end
  end

  defp authorize_scenario_fallback(_tenant_id, _missing_or_invalid_context),
    do: {:error, :authenticated_gl_tombstone_context_required}

  defp create_opts(tenant_id, nil), do: [tenant: tenant_id]
  defp create_opts(tenant_id, actor), do: [tenant: tenant_id, actor: actor]
end
