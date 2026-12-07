# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.QuoteWorkflow do
  @moduledoc """
  User-facing quote mutations.

  Every entry point requires a user or API actor in the quote's tenant with
  `finance:write`. Quarantine retries use the same boundary and must retain
  their initiating actor. Trusted reactor execution remains internal.
  """
  alias Backfill.Actor
  alias Backfill.Domains.Procurement
  alias Backfill.Inbound.Finance.{QuoteReactor, ReactorHelpers}
  alias Backfill.Permissions

  @document_type "quote"

  def process(tenant, params, opts \\ []) do
    with :ok <- authorize_write(tenant.id, opts) do
      ReactorHelpers.process_with_reactor(QuoteReactor, tenant, params, "inbound.quote", opts)
    end
  end

  @doc "Creates an API quote with the existing resource creation semantics."
  def create(tenant, attrs, opts \\ []) do
    with :ok <- authorize_write(tenant.id, opts) do
      attrs = attrs |> Map.delete("tenant_id") |> Map.put(:tenant_id, tenant.id)

      Procurement.create_canonical_quote(attrs,
        tenant: tenant.id,
        actor: Keyword.fetch!(opts, :actor)
      )
    end
  end

  def update(quote, attrs, opts \\ []) do
    with :ok <- authorize_write(quote.tenant_id, opts) do
      ReactorHelpers.update_document(quote, attrs, @document_type, opts)
    end
  end

  def delete(quote, opts \\ []) do
    with :ok <- authorize_write(quote.tenant_id, opts) do
      ReactorHelpers.delete_or_void_document(quote, @document_type, opts)
    end
  end

  defp authorize_write(tenant_id, opts) do
    case Keyword.get(opts, :actor) do
      %Actor{} = actor ->
        cond do
          is_nil(Actor.user_id(actor)) and is_nil(actor.api_client_id) ->
            {:error, :quote_actor_required}

          Actor.tenant_id(actor) != tenant_id or
              Keyword.get(opts, :tenant, tenant_id) != tenant_id ->
            {:error, :quote_actor_tenant_mismatch}

          not Permissions.has_permission?(actor, "finance:write") ->
            {:error, :quote_forbidden}

          true ->
            :ok
        end

      _ ->
        {:error, :quote_actor_required}
    end
  end
end
