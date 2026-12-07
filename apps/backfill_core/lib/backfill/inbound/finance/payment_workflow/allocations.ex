# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.PaymentWorkflow.Allocations do
  @moduledoc false

  import Ecto.Query
  alias Backfill.Provenance.Digest
  alias Backfill.Repo
  alias Backfill.Resources.Finance.Invoice
  alias Backfill.Resources.TenantConnection
  alias Backfill.TenantContext

  def prepare_api_allocations(tenant_id, params, context) do
    TenantContext.with(tenant_id, fn ->
      Repo.with_tenant(tenant_id, fn ->
        prepare_api_allocations_in_tenant(tenant_id, params, context)
      end)
    end)
  rescue
    Ecto.Query.CastError -> {:error, :payment_connection_invalid}
  end

  defp prepare_api_allocations_in_tenant(tenant_id, params, context) do
    with :ok <- validate_connection(tenant_id, Map.get(params, "connection_id")),
         {:ok, allocations} <- allocation_inputs(params),
         {:ok, prepared} <-
           prepare_allocation_inputs(tenant_id, params, allocations, context),
         {:ok, header_invoice_id} <-
           resolve_header_invoice(tenant_id, params, prepared),
         :ok <- validate_unique_invoice_allocations(prepared) do
      payload =
        params
        |> Map.put("allocations", Enum.map(prepared, & &1.allocation))
        |> maybe_put_header_invoice(header_invoice_id)

      {:ok, payload}
    end
  end

  defp validate_connection(tenant_id, connection_id) when is_binary(connection_id) do
    if Ecto.UUID.cast(connection_id) == :error do
      {:error, :payment_connection_invalid}
    else
      TenantConnection
      |> where(
        [connection],
        connection.tenant_id == ^tenant_id and connection.id == ^connection_id
      )
      |> Repo.one()
      |> case do
        %TenantConnection{} -> :ok
        nil -> {:error, :payment_connection_invalid}
      end
    end
  end

  defp validate_connection(_tenant_id, _connection_id),
    do: {:error, :payment_connection_invalid}

  defp allocation_inputs(params) do
    case Map.get(params, "allocations", []) do
      allocations when is_list(allocations) and allocations != [] ->
        {:ok, allocations}

      [] ->
        case Map.get(params, "invoice_id") do
          invoice_id when is_binary(invoice_id) and invoice_id != "" ->
            {:ok, [%{"invoice_id" => invoice_id, "amount" => Map.get(params, "amount")}]}

          _none ->
            {:ok, []}
        end

      _invalid ->
        {:error, :payment_allocation_invalid}
    end
  end

  defp prepare_allocation_inputs(tenant_id, params, allocations, context) do
    allocations
    |> Enum.reduce_while(
      {:ok, []},
      &prepare_allocation_input(&1, &2, tenant_id, params, context)
    )
    |> case do
      {:ok, prepared} ->
        {:ok, Enum.sort_by(prepared, & &1.allocation["allocation_id"])}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp prepare_allocation_input(allocation, {:ok, prepared}, tenant_id, params, context) do
    allocation = stringify_allocation(allocation)
    invoice_ref = Map.get(allocation, "invoice_id")

    case resolve_invoice(tenant_id, params, invoice_ref) do
      {:ok, invoice} ->
        allocation_id =
          case Map.get(allocation, "allocation_id") do
            id when is_binary(id) and id != "" -> id
            _missing -> deterministic_allocation_id(context, tenant_id, invoice.id)
          end

        exact =
          allocation
          |> Map.put("allocation_id", allocation_id)
          |> Map.put("invoice_id", to_string(invoice.id))

        {:cont, {:ok, [%{allocation: exact, invoice_id: invoice.id} | prepared]}}

      {:error, reason} ->
        {:halt, {:error, reason}}
    end
  end

  defp stringify_allocation(allocation) when is_map(allocation) do
    Map.new(allocation, fn {key, value} -> {to_string(key), value} end)
  end

  defp stringify_allocation(_invalid), do: %{}

  defp resolve_header_invoice(tenant_id, params, prepared) do
    case Map.get(params, "invoice_id") do
      invoice_ref when is_binary(invoice_ref) and invoice_ref != "" ->
        with {:ok, invoice} <- resolve_invoice(tenant_id, params, invoice_ref),
             true <-
               prepared == [] or
                 Enum.all?(prepared, &(&1.invoice_id == invoice.id)) do
          {:ok, to_string(invoice.id)}
        else
          false -> {:error, :payment_allocation_invoice_conflict}
          {:error, _reason} = error -> error
        end

      _none ->
        case Enum.uniq_by(prepared, & &1.invoice_id) do
          [%{invoice_id: invoice_id}] -> {:ok, to_string(invoice_id)}
          _none_or_multiple -> {:ok, nil}
        end
    end
  end

  defp validate_unique_invoice_allocations(prepared) do
    invoice_ids = Enum.map(prepared, & &1.invoice_id)

    if length(invoice_ids) == MapSet.size(MapSet.new(invoice_ids)) do
      :ok
    else
      {:error, :payment_allocation_invoice_duplicate}
    end
  end

  defp resolve_invoice(_tenant_id, _params, reference)
       when not is_binary(reference) or reference == "",
       do: {:error, :payment_invoice_dependency_missing}

  defp resolve_invoice(tenant_id, _params, reference) do
    if Ecto.UUID.cast(reference) == :error do
      {:error, :payment_invoice_uuid_required}
    else
      Invoice
      |> where([invoice], invoice.tenant_id == ^tenant_id and invoice.id == ^reference)
      |> Repo.all()
      |> case do
        [invoice] -> {:ok, invoice}
        [] -> {:error, :payment_invoice_dependency_missing}
        _duplicates -> {:error, :payment_invoice_dependency_ambiguous}
      end
    end
  end

  defp deterministic_allocation_id(context, tenant_id, invoice_id) do
    {_scope, command_key_hash} =
      Digest.idempotency(context.idempotency_scope, context.idempotency_key)

    digest =
      Digest.component("payment-api-allocation-id", %{
        "command_key_hash" => command_key_hash,
        "invoice_id" => to_string(invoice_id),
        "tenant_id" => tenant_id
      })

    "api-#{digest}"
  end

  defp maybe_put_header_invoice(params, nil), do: Map.delete(params, "invoice_id")
  defp maybe_put_header_invoice(params, invoice_id), do: Map.put(params, "invoice_id", invoice_id)
end
