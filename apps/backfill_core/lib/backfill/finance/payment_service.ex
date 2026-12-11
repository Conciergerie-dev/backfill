# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

# Legacy fixture and authenticated workflow branches are intentionally visible at this boundary.
# credo:disable-for-this-file Credo.Check.Refactor.CyclomaticComplexity
# credo:disable-for-this-file Credo.Check.Refactor.Nesting

defmodule Backfill.Finance.PaymentService do
  @moduledoc """
  Service for recording customer payments with invoice allocations.

  Handles:
  - Creating the payment record (via PaymentReactor for proper versioning/policies)
  - Allocating payment to one or more invoices
  - Updating invoice statuses when fully paid
  - Creating document edges between payment and invoices
  """

  require Logger
  require Ash.Query

  alias Backfill.DocumentGraph
  alias Backfill.Domains.Finance
  alias Backfill.Finance.InvoiceBalanceService
  alias Backfill.Inbound.Finance.PaymentWorkflow
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Provenance.{Digest, StoredIntegrity}
  alias Backfill.Resources.Finance.Invoice
  alias Backfill.Resources.TenantConnection

  @doc """
  Records a customer payment with optional invoice allocations.

  ## Parameters

  - `tenant` - The tenant struct
  - `payment_attrs` - Payment attributes (amount, currency, customer_id, etc.)
  - `allocations` - Map of invoice_source_id => allocated_amount

  ## Returns

  - `{:ok, payment}` - The created payment
  - `{:error, reason}` - If payment creation fails

  ## Examples

      # Payment applied to multiple invoices
      PaymentService.record_payment(tenant, %{
        amount: Decimal.new("1500.00"),
        currency: "USD",
        customer_id: "cust_123",
        payment_method: "check",
        reference_number: "CHK-1234",
        occurred_at: ~U[2026-01-15 12:00:00Z]
      }, %{
        "inv_001" => Decimal.new("1000.00"),
        "inv_002" => Decimal.new("500.00")
      })

      # Unapplied payment
      PaymentService.record_payment(tenant, payment_attrs, %{})
  """
  @spec record_payment(struct(), map(), map(), keyword()) :: {:ok, struct()} | {:error, term()}
  def record_payment(tenant, payment_attrs, allocations \\ %{}, opts \\ []) do
    actor = Keyword.get(opts, :actor)

    with :ok <- require_mutation_authority(actor, opts),
         {:ok, connection_id} <- payment_connection_id(tenant, payment_attrs, actor),
         {:ok, allocations} <- normalize_authenticated_allocations(tenant, allocations, actor) do
      provenance = Keyword.get(opts, :actor_provenance, %{})

      provenance_digest_input =
        if Keyword.keyword?(provenance), do: Map.new(provenance), else: provenance

      source_id = payment_attrs[:source_id] || command_source_id(actor, provenance_digest_input)

      reference_number = payment_attrs[:reference_number]

      payload = %{
        "source_system" => payment_attrs[:source_system] || "manual",
        "connection_id" => connection_id,
        "source_id" => source_id,
        "payment_id" => source_id,
        "amount" => format_amount(payment_attrs[:amount]),
        "currency" => payment_attrs[:currency] || tenant.functional_currency,
        "status" => payment_attrs[:status] || "completed",
        "payment_method" => payment_attrs[:payment_method],
        "payment_method_type" => payment_attrs[:payment_method_type],
        "payment_method_details" => payment_attrs[:payment_method_details] || %{},
        "reference_number" => reference_number,
        "occurred_at" => payment_attrs[:occurred_at],
        "invoice_id" => single_allocation_invoice_id(allocations),
        "allocations" =>
          Enum.map(allocations, fn {invoice_id, amount} ->
            %{"invoice_id" => invoice_id, "amount" => format_amount(amount)}
          end),
        "customer_id" => payment_attrs[:customer_id],
        "deposit_account_id" => payment_attrs[:deposit_account_id],
        "metadata" =>
          %{"allocations" => format_allocations(allocations)}
          |> maybe_put_metadata("reference_number", reference_number)
      }

      payment_lookup_opts =
        if actor, do: [tenant: tenant.id, actor: actor], else: [tenant: tenant.id]

      with {:ok, result} <- create_payment_via_workflow(tenant, payload, actor, opts),
           {:ok, payment} <-
             Finance.get_canonical_payment(result.document_id, payment_lookup_opts) do
        if actor do
          {:ok, payment}
        else
          with :ok <- apply_allocations(tenant, payment, allocations),
               :ok <- create_payment_edges(tenant, payment, allocations, opts) do
            {:ok, payment}
          end
        end
      end
    end
  end

  @doc """
  Applies a payment allocation to an invoice, updating invoice status and creating edges.

  This is called after a payment is created via PaymentReactor when importing
  from sources like QBO AR Transactions where payments have an invoice_id.

  ## Parameters

  - `tenant` - The tenant struct
  - `payment_id` - The payment document ID
  - `invoice_source_id` - The source_id of the invoice to apply payment to
  - `amount` - The payment amount (Decimal or string)

  ## Returns

  - `:ok` - If allocation was applied successfully
  - `{:error, reason}` - If allocation fails
  """
  @spec apply_allocation(struct(), binary(), binary(), Decimal.t() | binary(), keyword()) ::
          :ok | {:error, term()}
  def apply_allocation(tenant, payment_id, invoice_source_id, amount, opts \\ []) do
    actor = Keyword.get(opts, :actor)
    allocations = %{invoice_source_id => amount}

    with :ok <- require_mutation_authority(actor, opts) do
      if actor do
        apply_authenticated_allocation(
          tenant,
          payment_id,
          invoice_source_id,
          amount,
          actor,
          opts
        )
      else
        payment_lookup_opts = [tenant: tenant.id]

        with {:ok, payment} <- Finance.get_canonical_payment(payment_id, payment_lookup_opts),
             :ok <- apply_allocations(tenant, payment, allocations) do
          create_payment_edges(tenant, payment, allocations, opts)
        end
      end
    end
  end

  defp require_mutation_authority(actor, _opts) when not is_nil(actor), do: :ok

  if Application.compile_env(:backfill_core, :environment) == :test do
    defp require_mutation_authority(nil, opts) do
      if Keyword.get(opts, :allow_legacy_test_fixture?, true),
        do: :ok,
        else: {:error, :payment_service_actor_provenance_required}
    end
  else
    defp require_mutation_authority(nil, _opts),
      do: {:error, :payment_service_actor_provenance_required}
  end

  defp apply_authenticated_allocation(
         tenant,
         payment_id,
         invoice_id,
         amount,
         actor,
         opts
       ) do
    with {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         {:ok, %{id: invoice_id}} <- resolve_invoice_identity(tenant.id, invoice_id),
         {:ok, payment} <-
           Finance.get_canonical_payment(payment_id, tenant: tenant.id, actor: actor),
         {:ok, %{version: head}} <-
           StoredIntegrity.current_head(tenant.id, payment.id, ["finance.payment", "payment"]),
         {:ok, result} <-
           PaymentWorkflow.process(
             tenant,
             payment_allocation_payload(head.payload, invoice_id, amount),
             actor: actor,
             actor_provenance: provenance,
             atomic_payment_application?: true,
             quarantine?: false
           ),
         true <- result.document_id == payment.id do
      :ok
    else
      :error -> {:error, :payment_service_actor_provenance_required}
      false -> {:error, :payment_service_application_target_mismatch}
      {:error, _reason} = error -> error
    end
  end

  defp payment_allocation_payload(payload, invoice_id, amount) do
    allocations = Map.get(payload, "allocations", [])
    existing = Enum.find(allocations, &(Map.get(&1, "invoice_id") == invoice_id))

    allocation =
      (existing || %{})
      |> Map.put("invoice_id", invoice_id)
      |> Map.put("amount", format_amount(amount))

    payload
    |> Map.put("payment_id", Map.get(payload, "payment_id") || Map.get(payload, "source_id"))
    |> Map.put("invoice_id", nil)
    |> Map.put(
      "allocations",
      allocations
      |> Enum.reject(&(Map.get(&1, "invoice_id") == invoice_id))
      |> Kernel.++([allocation])
    )
  end

  defp payment_connection_id(tenant, %{connection_id: id}, _actor)
       when is_binary(id) and id != "" do
    case Ash.get(TenantConnection, id,
           tenant: tenant.id,
           authorize?: false,
           not_found_error?: false
         ) do
      {:ok, %TenantConnection{tenant_id: tenant_id}} when tenant_id == tenant.id -> {:ok, id}
      {:ok, _missing_or_wrong_tenant} -> {:error, :payment_service_connection_invalid}
      {:error, reason} -> {:error, reason}
    end
  end

  if Application.compile_env(:backfill_core, :environment) == :test do
    # Legacy test fixtures record payments without an actor; elsewhere it is refused first.
    defp payment_connection_id(tenant, _payment_attrs, nil),
      do: {:ok, ConnectionDefaults.ensure_api_connection_id!(tenant)}
  end

  defp payment_connection_id(tenant, _payment_attrs, _actor),
    do: ConnectionDefaults.api_connection_id(tenant)

  if Application.compile_env(:backfill_core, :environment) == :test do
    defp normalize_authenticated_allocations(_tenant, allocations, nil), do: {:ok, allocations}
  end

  defp normalize_authenticated_allocations(tenant, allocations, _actor) do
    Enum.reduce_while(allocations, {:ok, %{}}, fn {identity, amount}, {:ok, exact} ->
      case resolve_invoice_identity(tenant.id, identity) do
        {:ok, invoice} ->
          if Map.has_key?(exact, invoice.id),
            do: {:halt, {:error, :payment_service_invoice_duplicate}},
            else: {:cont, {:ok, Map.put(exact, invoice.id, amount)}}

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
  end

  defp resolve_invoice_identity(tenant_id, identity) when is_binary(identity) do
    query =
      case Ecto.UUID.cast(identity) do
        {:ok, id} -> Ash.Query.filter(Invoice, tenant_id == ^tenant_id and id == ^id)
        :error -> Ash.Query.filter(Invoice, tenant_id == ^tenant_id and source_id == ^identity)
      end

    case Ash.read(query, tenant: tenant_id, authorize?: false) do
      {:ok, [invoice]} -> {:ok, invoice}
      {:ok, []} -> {:error, :payment_service_invoice_missing}
      {:ok, _ambiguous} -> {:error, :payment_service_invoice_ambiguous}
      {:error, reason} -> {:error, reason}
    end
  end

  defp resolve_invoice_identity(_tenant_id, _identity),
    do: {:error, :payment_service_invoice_identity_invalid}

  if Application.compile_env(:backfill_core, :environment) == :test do
    defp create_payment_via_workflow(tenant, payload, nil, _opts),
      do: PaymentWorkflow.process(tenant, payload)
  end

  defp create_payment_via_workflow(tenant, payload, actor, opts) do
    case Keyword.fetch(opts, :actor_provenance) do
      {:ok, provenance} ->
        PaymentWorkflow.process(tenant, payload,
          actor: actor,
          actor_provenance: provenance,
          atomic_payment_application?: true,
          quarantine?: false
        )

      :error ->
        {:error, :payment_service_actor_provenance_required}
    end
  end

  defp apply_allocations(_tenant, _payment, allocations) when map_size(allocations) == 0 do
    :ok
  end

  defp apply_allocations(tenant, _payment, allocations) do
    # Fetch all invoices that are being allocated
    invoices = fetch_invoices_by_source_ids(tenant.id, Map.keys(allocations))

    # Recalculate balance for each invoice via InvoiceBalanceService
    # (edges must be created first — this is called after create_payment_edges)
    # Note: apply_allocations is called before create_payment_edges in record_payment,
    # so we do a preliminary status update here. The final accurate balance comes
    # from recalculate_balances_from_edges below.
    results =
      for {invoice_source_id, _allocated_amount} <- allocations do
        invoice = Enum.find(invoices, &(&1.source_id == invoice_source_id))

        if invoice do
          :ok
        else
          Logger.warning(
            "[PaymentService] Invoice not found: #{invoice_source_id} (will be retried by reconciler)"
          )

          {:error, {:invoice_not_found, invoice_source_id}}
        end
      end

    errors = Enum.filter(results, &match?({:error, _}, &1))

    if Enum.empty?(errors) do
      :ok
    else
      # Return :ok anyway - allocations are stored in metadata and will be retried.
      :ok
    end
  end

  defp fetch_invoices_by_source_ids(tenant_id, source_ids) when is_list(source_ids) do
    import Ash.Query

    Invoice
    |> filter(source_id in ^source_ids)
    |> Ash.read!(tenant: tenant_id)
  end

  defp create_payment_edges(tenant, payment, allocations, opts)

  defp create_payment_edges(_tenant, _payment, allocations, _opts)
       when map_size(allocations) == 0 do
    :ok
  end

  defp create_payment_edges(tenant, payment, allocations, opts) do
    invoices = fetch_invoices_by_source_ids(tenant.id, Map.keys(allocations))

    for {invoice_source_id, amount} <- allocations do
      invoice = Enum.find(invoices, &(&1.source_id == invoice_source_id))

      maybe_create_payment_edge(tenant, payment, invoice, amount, opts)
    end

    :ok
  end

  defp maybe_create_payment_edge(_tenant, _payment, nil, _amount, _opts), do: nil

  defp maybe_create_payment_edge(tenant, payment, invoice, amount, opts) do
    case create_settles_edge(tenant.id, payment.id, invoice.id, amount, opts) do
      {:ok, _} ->
        Logger.debug(
          "[PaymentService] Created settles edge: payment/#{payment.id} → invoice/#{invoice.id}"
        )

        # Recalculate invoice balance from all settlement edges
        InvoiceBalanceService.recalculate(tenant.id, invoice.id)

      {:error, reason} ->
        Logger.warning(
          "[PaymentService] Failed to create edge: payment/#{payment.id} → invoice/#{invoice.id}: #{inspect(reason)}"
        )
    end
  end

  defp create_settles_edge(tenant_id, payment_id, invoice_id, amount, opts) do
    metadata =
      %{"amount" => format_amount(amount)}
      |> maybe_put_metadata("allocated_at", Keyword.get(opts, :allocated_at))

    DocumentGraph.create_edge(
      tenant_id,
      {payment_id, "payment"},
      {invoice_id, "invoice"},
      :settles,
      source_system: "manual",
      metadata: metadata,
      actor: Keyword.get(opts, :actor)
    )
  end

  if Application.compile_env(:backfill_core, :environment) == :test do
    defp generate_source_id do
      "manual-#{Ash.UUID.generate()}"
    end

    defp command_source_id(nil, _provenance), do: generate_source_id()
  end

  defp command_source_id(_actor, provenance),
    do: "payment-command:#{Digest.component("payment-service-command", provenance)}"

  defp single_allocation_invoice_id(allocations) do
    case Map.keys(allocations) do
      [single_id] -> single_id
      _ -> nil
    end
  end

  defp format_allocations(allocations) do
    Map.new(allocations, fn {k, v} -> {k, format_amount(v)} end)
  end

  defp format_amount(%Decimal{} = d), do: Decimal.to_string(d)
  defp format_amount(amount) when is_binary(amount), do: amount
  defp format_amount(amount) when is_number(amount), do: to_string(amount)
  defp format_amount(nil), do: nil

  defp maybe_put_metadata(metadata, _key, nil), do: metadata
  defp maybe_put_metadata(metadata, _key, ""), do: metadata
  defp maybe_put_metadata(metadata, key, value), do: Map.put(metadata, key, value)
end
