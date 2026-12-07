# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.PaymentLive.Data do
  @moduledoc """
  Data loading, filtering, sorting, and saved views for PaymentLive.

  All public functions accept a socket and return a socket (no tuple wrapping).
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3]

  require Ash.Query

  alias Ash.Query
  alias Backfill.Contracts.Surface.PaymentProjectionData
  alias Backfill.Documents.ListPage
  alias Backfill.Domains.{Document, Finance}
  alias Backfill.Finance.CashList
  alias Backfill.Inbound.Finance.PaymentWorkflow
  alias Backfill.Resources.CanonicalVersion
  alias BackfillWeb.Helpers.AccountOptions
  alias BackfillWeb.Helpers.DocumentDetail
  alias BackfillWeb.Helpers.DocumentTotalsSource
  alias BackfillWeb.Helpers.ListPage.Pagination

  # ============================================================================
  # Payment Loading
  # ============================================================================

  def export_query(socket) do
    Pagination.query(socket, &CashList.payments/4,
      customer_id: socket.assigns[:customer_filter],
      import_job_id: socket.assigns[:import_job_id]
    )
  end

  def load_payments(socket) do
    tenant = socket.assigns.tenant
    query = export_query(socket) |> Query.load(:customer)

    Pagination.load(
      socket,
      query,
      [payments: [], payment_rows: %{}, grouped_payments: nil],
      fn socket, payments ->
        grouped =
          if socket.assigns.group_by, do: group_payments(payments, socket.assigns.group_by)

        payment_rows = project_payment_rows(payments, tenant.id, socket.assigns[:actor])

        socket
        |> assign(:payments, payments)
        |> assign(:payment_rows, payment_rows)
        |> assign(:grouped_payments, grouped)
      end
    )
  end

  def load_payment_detail(socket, payment_id) do
    tenant = socket.assigns.tenant

    with {:ok, payment} <-
           Finance.get_canonical_payment(payment_id,
             tenant: tenant.id,
             actor: socket.assigns[:actor]
           ),
         {:ok, detail} <- DocumentDetail.load(payment.id, tenant.id) do
      allocations =
        load_payment_allocations(payment, detail.versions, tenant.id, socket.assigns[:actor])

      socket
      |> DocumentDetail.assign_detail(detail, :selected_payment, payment)
      |> assign(
        :page_title,
        "Payment • #{payment.source_id || BackfillWeb.Helpers.Formatting.truncate_id(payment.id)}"
      )
      |> assign(:payment_allocations, allocations)
      |> assign(
        :payment_detail_calculation,
        DocumentTotalsSource.persisted_calculation(detail.payload)
      )
    else
      {:error, _} ->
        socket
        |> assign(:page_title, "Payments")
        |> assign(:selected_payment, nil)
        |> assign(:payment_detail_calculation, nil)
    end
  end

  # ============================================================================
  # Allocation Loading
  # ============================================================================

  defp load_payment_allocations(payment, versions, tenant_id, actor) do
    case load_allocations_from_edges(payment.id, tenant_id, actor) do
      [] ->
        load_allocations_from_metadata(payment, versions, tenant_id, actor)

      edges ->
        edges
    end
  end

  defp load_allocations_from_edges(payment_id, tenant_id, actor) do
    case Document.get_edges_from_document(payment_id, tenant: tenant_id, actor: actor) do
      {:ok, edges} ->
        edges
        |> Enum.filter(fn edge ->
          edge.edge_type == :settles and edge.target_document_type == "invoice" and
            get_in(edge.metadata || %{}, ["application_status"]) != "withdrawn"
        end)
        |> Enum.map(fn edge ->
          invoice = find_invoice_by_id(edge.target_document_id, tenant_id, actor)
          amount = get_in(edge.metadata, ["amount"])

          %{
            invoice_source_id: invoice && invoice.source_id,
            invoice: invoice,
            amount: amount || (invoice && invoice.total_amount)
          }
        end)

      _ ->
        []
    end
  end

  defp load_allocations_from_metadata(payment, versions, tenant_id, actor) do
    latest_version = Enum.find(versions, & &1.latest) || List.first(versions)
    payload = if latest_version, do: latest_version.payload || %{}, else: %{}

    allocation_map =
      case payload["metadata"] do
        %{"allocations" => allocs} when is_map(allocs) -> allocs
        _ -> if payment.invoice_id, do: %{payment.invoice_id => payment.amount}, else: %{}
      end

    Enum.map(allocation_map, fn {invoice_source_id, amount} ->
      invoice = find_invoice_by_source_id(invoice_source_id, tenant_id, actor)

      %{
        invoice_source_id: invoice_source_id,
        invoice: invoice,
        amount: amount
      }
    end)
  end

  # ============================================================================
  # Invoice Lookups
  # ============================================================================

  def find_invoice_by_id(invoice_id, tenant_id, actor) do
    case Finance.get_canonical_invoice(invoice_id, tenant: tenant_id, actor: actor) do
      {:ok, invoice} -> invoice
      _ -> nil
    end
  end

  def find_invoice_by_source_id(source_id, tenant_id, actor) do
    Backfill.Resources.Finance.Invoice
    |> Query.for_read(:read, %{}, actor: actor, tenant: tenant_id)
    |> Query.filter(source_id == ^source_id)
    |> Query.limit(1)
    |> Ash.read!()
    |> List.first()
  end

  def prefill_from_invoice(socket, nil), do: socket
  def prefill_from_invoice(socket, ""), do: socket

  def prefill_from_invoice(socket, invoice_id) do
    tenant_id = socket.assigns.tenant.id

    case find_invoice_by_id(invoice_id, tenant_id, socket.assigns[:actor]) do
      nil ->
        socket

      invoice ->
        balance_due = calculate_invoice_balance(invoice, tenant_id, socket.assigns[:actor])
        amount_str = Decimal.to_string(balance_due)
        invoice_key = invoice.id

        socket =
          socket
          |> assign(:selected_customer_id, invoice.customer_id || "")
          |> assign(
            :form,
            Phoenix.Component.to_form(%{
              "amount" => amount_str,
              "currency" => invoice.currency,
              "customer_id" => invoice.customer_id || "",
              "occurred_at" => Date.to_iso8601(Date.utc_today()),
              "payment_method" => "",
              "reference_number" => ""
            })
          )
          |> load_customer_invoices(invoice.customer_id || "")

        if Enum.any?(socket.assigns.customer_invoices, &(&1.id == invoice_key)) do
          socket
          |> assign(:selected_invoices, MapSet.new([invoice_key]))
          |> assign(:allocations, %{invoice_key => amount_str})
        else
          socket
        end
    end
  end

  def calculate_invoice_balance(invoice, _tenant_id, _actor) do
    # Use the balance_due maintained by InvoiceBalanceService, which accounts
    # for both payments and credit memo applications via :settles edges.
    (invoice.balance_due || invoice.total_amount || Decimal.new(0))
    |> Decimal.max(Decimal.new(0))
  end

  # ============================================================================
  # Filtering & Sorting
  # ============================================================================

  def group_payments(payments, "status") do
    Enum.group_by(payments, & &1.status)
  end

  def group_payments(payments, "payment_method") do
    Enum.group_by(payments, & &1.payment_method)
  end

  def group_payments(payments, "month"),
    do: ListPage.group_by_month(payments, &(&1.occurred_at || &1.inserted_at))

  def group_payments(payments, _), do: %{"All" => payments}

  defp project_payment_rows(payments, tenant_id, actor) do
    payloads = latest_payment_payloads(payments, tenant_id, actor)

    Map.new(payments, fn payment ->
      {payment.id, project_payment_row(payment, tenant_id, actor, payloads)}
    end)
  end

  @doc false
  def project_payment_row(payment, _tenant_id, _actor, payloads) do
    PaymentProjectionData.list_row(payment, payload: Map.get(payloads, payment.id, %{}))
  end

  @doc false
  def latest_payment_payloads([], _tenant_id, _actor), do: %{}

  @doc false
  def latest_payment_payloads(payments, tenant_id, actor) do
    document_ids = Enum.map(payments, & &1.id)

    CanonicalVersion
    |> Query.for_read(:read, %{}, actor: actor, tenant: tenant_id)
    |> Query.filter(
      document_id in ^document_ids and latest == true and document_type == "payment"
    )
    |> Ash.read!()
    |> Map.new(fn version -> {version.document_id, version.payload || %{}} end)
  end

  # ============================================================================
  # Form Data Loading
  # ============================================================================

  def load_filter_customers(socket) do
    tenant = socket.assigns.tenant

    case Finance.list_canonical_customers(tenant: tenant.id, actor: socket.assigns[:actor]) do
      {:ok, customers} ->
        assign(
          socket,
          :filter_customers,
          Enum.map(customers, &%{id: to_string(&1.id), name: &1.name})
        )

      _ ->
        socket
    end
  end

  def load_form_customers(socket) do
    tenant = socket.assigns.tenant

    case Finance.list_canonical_customers(tenant: tenant.id, actor: socket.assigns[:actor]) do
      {:ok, customers} -> assign(socket, :customers, customers)
      _ -> assign(socket, :customers, [])
    end
  end

  def load_deposit_account_options(socket) do
    options =
      AccountOptions.cash_account_options(socket.assigns.tenant.id, socket.assigns[:actor])

    assign(socket, :deposit_account_options, options)
  end

  def load_all_invoices(socket) do
    tenant = socket.assigns.tenant

    invoices =
      Backfill.Resources.Finance.Invoice
      |> Query.for_read(:read, %{}, actor: socket.assigns[:actor], tenant: tenant.id)
      |> Query.filter(approval_status in [:draft, :approved])
      |> Query.sort(document_date: :asc)
      |> Query.limit(200)
      |> Ash.read!()

    invoices_with_balance =
      Enum.map(invoices, fn invoice ->
        balance = calculate_invoice_balance(invoice, tenant.id, socket.assigns[:actor])
        Map.put(invoice, :balance_due, balance)
      end)

    assign(socket, :all_invoices, invoices_with_balance)
  end

  def load_customer_invoices(socket, "") do
    assign(socket, :customer_invoices, [])
  end

  def load_customer_invoices(socket, nil) do
    assign(socket, :customer_invoices, [])
  end

  def load_customer_invoices(socket, customer_id) do
    form_mode = socket.assigns[:form_mode]
    current_allocations = socket.assigns[:allocations] || %{}
    currency = socket.assigns.form[:currency].value
    functional_currency = socket.assigns.tenant.functional_currency

    customer_invoices =
      socket.assigns.all_invoices
      |> Enum.filter(fn invoice ->
        currency == functional_currency and invoice.customer_id == customer_id and
          invoice.currency == currency and
          ((invoice.payment_status != :paid and
              Decimal.gt?(invoice.balance_due, Decimal.new(0))) or
             (form_mode == :edit and Map.has_key?(current_allocations, invoice.id)))
      end)

    assign(socket, :customer_invoices, customer_invoices)
  end

  def load_payment_for_edit(socket, payment_id) do
    case Finance.get_canonical_payment(payment_id,
           tenant: socket.assigns.tenant.id,
           actor: socket.assigns[:actor]
         ) do
      {:ok, payment} ->
        latest_payload = latest_payment_payload(socket, payment)
        form_data = payment_form_data(payment, latest_payload)

        {allocations, allocation_ids} =
          edit_allocations(
            payment,
            latest_payload,
            socket.assigns.tenant.id,
            socket.assigns[:actor]
          )

        customer_id = payment.customer_id || ""

        socket
        |> assign(:form, Phoenix.Component.to_form(form_data))
        |> assign(:selected_payment, payment)
        |> assign(:form_mode, :edit)
        |> assign(:selected_id, payment_id)
        |> assign(:selected_customer_id, customer_id)
        |> assign(:allocations, allocations)
        |> assign(:original_allocations, allocations)
        |> assign(:allocation_ids, allocation_ids)
        |> assign(:selected_invoices, MapSet.new(Map.keys(allocations)))
        |> load_customer_invoices(customer_id)
        |> assign(:deposit_account_id, payment.deposit_account_id)

      {:error, _} ->
        socket
        |> Phoenix.LiveView.put_flash(:error, "Payment not found")
        |> Phoenix.LiveView.push_navigate(to: "/payments")
    end
  end

  defp latest_payment_payload(socket, payment) do
    case Document.get_latest_document_version(payment.id,
           tenant: socket.assigns.tenant.id,
           actor: socket.assigns[:actor]
         ) do
      {:ok, version} -> version.payload || %{}
      {:error, _error} -> %{}
    end
  end

  defp payment_form_data(payment, latest_payload) do
    %{
      "amount" => payment.amount && Decimal.to_string(payment.amount),
      "currency" => payment.currency,
      "payment_method" => payment.payment_method,
      "occurred_at" =>
        payment.occurred_at && Date.to_iso8601(DateTime.to_date(payment.occurred_at)),
      "customer_id" => payment.customer_id,
      "reference_number" =>
        latest_payload["reference_number"] ||
          get_in(payment.metadata || %{}, ["reference_number"])
    }
  end

  defp edit_allocations(payment, latest_payload, tenant_id, actor) do
    edges = load_allocations_from_edges(payment.id, tenant_id, actor)

    if edges == [] do
      legacy_edit_allocations(payment, latest_payload, tenant_id, actor)
    else
      allocations =
        Map.new(edges, fn allocation ->
          {allocation.invoice.id, to_string(allocation.amount)}
        end)

      {allocations, active_allocation_ids(payment.id, tenant_id, actor)}
    end
  end

  defp active_allocation_ids(payment_id, tenant_id, actor) do
    case Document.get_edges_from_document(payment_id, tenant: tenant_id, actor: actor) do
      {:ok, payment_edges} ->
        payment_edges
        |> Enum.filter(fn edge ->
          edge.edge_type == :settles and edge.target_document_type == "invoice" and
            get_in(edge.metadata || %{}, ["application_status"]) != "withdrawn"
        end)
        |> Map.new(fn edge ->
          {edge.target_document_id, get_in(edge.metadata || %{}, ["allocation_id"])}
        end)

      _error ->
        %{}
    end
  end

  defp legacy_edit_allocations(payment, latest_payload, tenant_id, actor) do
    allocation_map =
      case get_in(latest_payload, ["metadata", "allocations"]) do
        allocations when is_map(allocations) -> allocations
        _none when not is_nil(payment.invoice_id) -> %{payment.invoice_id => payment.amount}
        _none -> %{}
      end

    allocations =
      Enum.reduce(allocation_map, %{}, fn {reference, amount}, exact ->
        invoice =
          find_invoice_by_id(reference, tenant_id, actor) ||
            find_invoice_by_source_id(reference, tenant_id, actor)

        if invoice, do: Map.put(exact, invoice.id, to_string(amount)), else: exact
      end)

    allocation_ids =
      latest_payload
      |> Map.get("allocations", [])
      |> Enum.reduce(%{}, fn allocation, ids ->
        invoice_id = allocation["invoice_id"]
        allocation_id = allocation["allocation_id"]

        if is_binary(invoice_id) and is_binary(allocation_id),
          do: Map.put(ids, invoice_id, allocation_id),
          else: ids
      end)

    {allocations, allocation_ids}
  end

  # ============================================================================
  # Bulk Deposit Assignment Event Handlers
  # ============================================================================

  def handle_close_bulk_deposit_assignment(socket) do
    {:noreply,
     socket
     |> assign(:bulk_assigning_deposit_account, false)
     |> assign(:bulk_deposit_account_id, nil)}
  end

  def handle_save_bulk_deposit_assignment(socket) do
    deposit_account_id = socket.assigns.bulk_deposit_account_id
    selected_ids = socket.assigns.selected_ids
    tenant = socket.assigns.tenant

    if is_nil(deposit_account_id) or deposit_account_id == "" do
      {:noreply, put_flash(socket, :error, "Please select a deposit account")}
    else
      selected_set = MapSet.new(selected_ids)
      records = Enum.filter(socket.assigns.payments, &MapSet.member?(selected_set, &1.id))
      missing_count = MapSet.size(selected_set) - length(records)
      command_key = socket.assigns.payment_bulk_command_key

      provenance = [
        surface: :ui,
        action: :bulk_assign_deposit_account,
        idempotency_key: command_key,
        idempotency_scope: "payment:ui:bulk",
        correlation_id: command_key,
        executor_id: "BackfillWeb.Canonical.PaymentLive:bulk_assign_deposit_account"
      ]

      {success_count, failure_count} =
        case PaymentWorkflow.perform_bulk_action(
               tenant,
               records,
               :assign_deposit_account,
               deposit_account_id,
               actor: socket.assigns[:actor],
               actor_provenance: provenance
             ) do
          {:ok, summary} ->
            {summary.success_count, summary.failure_count + missing_count}

          {:error, _reason} ->
            {0, MapSet.size(selected_set)}
        end

      flash_message =
        cond do
          failure_count == 0 ->
            "Assigned deposit account to #{success_count} payment(s)"

          success_count == 0 ->
            "Failed to assign deposit account to all payments"

          true ->
            "Assigned to #{success_count} payment(s), #{failure_count} failed"
        end

      flash_type = if failure_count == 0, do: :info, else: :warning

      {:noreply,
       socket
       |> assign(:bulk_assigning_deposit_account, false)
       |> assign(:bulk_deposit_account_id, nil)
       |> assign(:payment_bulk_command_key, Ecto.UUID.generate())
       |> assign(:selected_ids, MapSet.new())
       |> load_payments()
       |> put_flash(flash_type, flash_message)}
    end
  end
end
