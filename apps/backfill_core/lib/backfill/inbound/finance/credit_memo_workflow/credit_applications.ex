# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.CreditMemoWorkflow.CreditApplications do
  @moduledoc false

  import Ecto.Query
  alias Backfill.Finance.CreditBalance
  alias Backfill.Provenance.CreditMemoApplication
  alias Backfill.Provenance.ResourcePropagation
  alias Backfill.Provenance.Specs.CreditMemo, as: CreditMemoSpec
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalMutation
  alias Backfill.Resources.DocumentEdge
  alias Backfill.TenantContext

  def lifecycle_application_opts(
        _tenant,
        _credit_memo,
        action,
        _route_action,
        _event_key,
        _payload,
        _mutation_context,
        opts
      )
      when action not in [:void, :delete],
      do: {:ok, opts}

  def lifecycle_application_opts(
        _tenant,
        credit_memo,
        action,
        _route_action,
        event_key,
        payload,
        mutation_context,
        opts
      ) do
    with {:ok, base_applications, desired_applications} <-
           accepted_application_state(
             mutation_context,
             event_key,
             credit_memo,
             action,
             nil
           ) do
      {:ok,
       credit_memo_application_opts(
         mutation_context,
         action,
         payload,
         base_applications,
         desired_applications,
         opts
       )}
    end
  end

  def credit_memo_application_opts(
        mutation_context,
        route_action,
        payload,
        base_applications,
        desired_applications,
        opts
      ) do
    companion =
      CreditMemoApplication.new(
        mutation_context,
        route_action,
        :update,
        payload,
        Keyword.merge(opts,
          base_applications: base_applications,
          desired_applications: desired_applications
        )
      )

    opts
    |> Keyword.delete(:credit_memo_application_fault)
    |> Keyword.put(:atomic_companion, companion)
    |> Keyword.put(:atomic_companion_evidence, companion.source_evidence)
  end

  def accepted_application_state(context, event_key, credit_memo, action, change) do
    case ResourcePropagation.accepted_actor_mutation(
           CreditMemoSpec,
           context.tenant_id,
           context,
           event_key
         ) do
      {_group,
       %CanonicalMutation{
         document_id: document_id,
         command: %{
           "application_evidence" => %{
             "state" => %{
               "allocations" => desired,
               "base_allocations" => base
             }
           }
         }
       }}
      when document_id == credit_memo.id ->
        {:ok, base, desired}

      {_group, %CanonicalMutation{document_id: document_id}}
      when document_id != credit_memo.id ->
        {:error, :resource_update_target_mismatch}

      {_group, %CanonicalMutation{}} ->
        {:error, :credit_memo_application_evidence_missing}

      nil ->
        with {:ok, base} <- application_snapshot(context.tenant_id, credit_memo.id),
             {:ok, desired} <- apply_application_change(base, credit_memo.id, action, change) do
          {:ok, base, desired}
        end
    end
  end

  defp application_snapshot(tenant_id, credit_memo_id) do
    applications =
      TenantContext.with(tenant_id, fn ->
        Repo.with_tenant(tenant_id, fn ->
          DocumentEdge
          |> where(
            [edge],
            edge.tenant_id == ^tenant_id and edge.source_document_id == ^credit_memo_id and
              edge.edge_type == :settles and edge.target_document_type == "invoice"
          )
          |> order_by([edge], asc: edge.target_document_id)
          |> Repo.all()
        end)
      end)
      |> Enum.filter(&active_application_edge?/1)
      |> Enum.reduce_while({:ok, []}, fn edge, {:ok, snapshots} ->
        case application_edge_snapshot(edge, credit_memo_id) do
          {:ok, snapshot} -> {:cont, {:ok, [snapshot | snapshots]}}
          {:error, _reason} = error -> {:halt, error}
        end
      end)

    case applications do
      {:ok, snapshots} ->
        {:ok, Enum.sort_by(snapshots, &{&1["invoice_id"], &1["allocation_id"]})}

      {:error, _reason} = error ->
        error
    end
  end

  defp application_edge_snapshot(edge, credit_memo_id) do
    case Decimal.cast(get_in(edge.metadata || %{}, ["amount"])) do
      {:ok, amount} ->
        if Decimal.compare(amount, 0) == :gt do
          {:ok,
           %{
             "allocated_at" => get_in(edge.metadata || %{}, ["allocated_at"]),
             "allocation_id" =>
               get_in(edge.metadata || %{}, ["allocation_id"]) ||
                 CreditMemoApplication.allocation_id(
                   credit_memo_id,
                   edge.target_document_id
                 ),
             "amount" => CreditBalance.decimal_string(amount),
             "invoice_id" => edge.target_document_id
           }}
        else
          {:error, :credit_memo_settlement_edge_amount_invalid}
        end

      _invalid ->
        {:error, :credit_memo_settlement_edge_amount_invalid}
    end
  end

  defp active_application_edge?(edge),
    do: get_in(edge.metadata || %{}, ["application_status"]) != "withdrawn"

  def normalized_application_change(:apply, allocations) when is_map(allocations) do
    allocations
    |> Enum.reduce_while({:ok, []}, fn {invoice_id, amount}, {:ok, normalized} ->
      with {:ok, invoice_id} <- cast_uuid(invoice_id, :credit_memo_invoice_id_invalid),
           {:ok, amount} <- CreditBalance.positive_allocation(amount) do
        {:cont,
         {:ok,
          [
            %{"amount" => CreditBalance.decimal_string(amount), "invoice_id" => invoice_id}
            | normalized
          ]}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, normalized} -> {:ok, Enum.sort_by(normalized, & &1["invoice_id"])}
      {:error, _reason} = error -> error
    end
  end

  def normalized_application_change(:unapply, invoice_id) do
    with {:ok, invoice_id} <- cast_uuid(invoice_id, :credit_memo_invoice_id_invalid) do
      {:ok, %{"invoice_id" => invoice_id}}
    end
  end

  defp apply_application_change(base, credit_memo_id, :apply, changes) do
    desired = Map.new(base, &{&1["invoice_id"], &1})

    desired =
      Enum.reduce(changes, desired, fn change, acc ->
        invoice_id = change["invoice_id"]

        application = %{
          "allocated_at" => Map.get(acc[invoice_id] || %{}, "allocated_at"),
          "allocation_id" => CreditMemoApplication.allocation_id(credit_memo_id, invoice_id),
          "amount" => change["amount"],
          "invoice_id" => invoice_id
        }

        Map.put(acc, invoice_id, application)
      end)

    {:ok, desired |> Map.values() |> Enum.sort_by(& &1["invoice_id"])}
  end

  defp apply_application_change(base, _credit_memo_id, :unapply, %{
         "invoice_id" => invoice_id
       }) do
    if Enum.any?(base, &(&1["invoice_id"] == invoice_id)) do
      {:ok, Enum.reject(base, &(&1["invoice_id"] == invoice_id))}
    else
      {:error, :credit_memo_application_missing}
    end
  end

  defp apply_application_change(_base, _credit_memo_id, action, _change)
       when action in [:void, :delete],
       do: {:ok, []}

  defp cast_uuid(value, reason) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, reason}
    end
  end
end
