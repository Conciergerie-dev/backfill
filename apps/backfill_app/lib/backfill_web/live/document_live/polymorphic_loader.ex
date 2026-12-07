# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.DocumentLive.PolymorphicLoader do
  @moduledoc """
  Helper module to load different document types for the Admin UI.
  Supports pagination for virtualized list display.
  """

  @behaviour BackfillWeb.Live.DocumentLive.PolymorphicLoader.Behaviour

  alias Ash.Query
  alias Ash.Resource.Info, as: ResourceInfo

  alias Backfill.Resources.Finance.{
    BankTransaction,
    CreditMemo,
    Customer,
    Dispute,
    Invoice,
    Item,
    Payment,
    Payout,
    RefundReceipt,
    Subscription,
    Transfer,
    Vendor,
    VendorBill,
    VendorCredit
  }

  require Ash.Query

  # Configuration for each document type:
  # {label, type_key, resource, display_id_fields, timestamp_field, amount_field, status_override}
  #
  # display_id_fields: list of fields to try in order (first non-nil wins)
  # timestamp_field: which field to use for timestamp
  # amount_field: :total_amount, :amount, or nil
  # status_override: nil (use :status field), :active_field (use :active boolean), or a static string
  @type_configs [
    {"Invoices", "invoice", Invoice, [:document_number, :source_id], :recorded_at, :total_amount,
     nil},
    {"Credit Memos", "credit_memo", CreditMemo, [:document_number, :source_id], :issued_at,
     :total_amount, nil},
    {"Payments", "payment", Payment, [:source_id], :occurred_at, :amount, nil},
    {"Refunds", "refund", RefundReceipt, [:document_number, :source_id], :refund_date,
     :total_amount, nil},
    {"Payouts", "payout", Payout, [:source_id], :arrival_date, :amount, nil},
    {"Transfers", "transfer", Transfer, [:source_id], :inserted_at, :amount, nil},
    {"Disputes", "dispute", Dispute, [:source_id], :created_at, :amount, nil},
    {"Subscriptions", "subscription", Subscription, [:source_id], :inserted_at, nil, nil},
    {"Customers", "customer", Customer, [:name], :inserted_at, nil, "active"},
    {"Items", "item", Item, [:name], :inserted_at, nil, :active_field},
    {"Vendors", "vendor", Vendor, [:name], :inserted_at, nil, "active"},
    {"Bills", "vendor_bill", VendorBill, [:document_number, :source_id], :inserted_at,
     :total_amount, nil},
    {"Vendor Credits", "vendor_credit", VendorCredit, [:document_number, :source_id],
     :inserted_at, :total_amount, nil},
    {"Bank Transactions", "bank_transaction", BankTransaction, [:source_id], :posted_at, :amount,
     nil}
  ]

  # Build the supported_types list from config
  @supported_types Enum.map(@type_configs, fn {label, key, resource, _, _, _, _} ->
                     {label, key, resource}
                   end)

  # Build a lookup map for normalize_doc
  @type_config_map Map.new(@type_configs, fn {label, key, resource, display_fields, ts, amt,
                                              status} ->
                     {resource,
                      %{
                        # "Invoices" -> "Invoice"
                        type: String.replace(label, ~r/s$/, ""),
                        type_key: key,
                        display_id_fields: display_fields,
                        timestamp_field: ts,
                        amount_field: amt,
                        status_override: status
                      }}
                   end)

  @doc """
  Returns list of supported document types as {label, key, module} tuples.
  """
  def supported_types, do: @supported_types

  @doc """
  Returns list of source systems available in the database.
  """
  def source_systems do
    ["stripe", "stripe_financial_connections", "quickbooks", "shopify", "manual", "csv"]
  end

  @doc """
  Returns list of document statuses.
  """
  def statuses do
    ["draft", "pending_approval", "approved", "rejected", "void", "active", "inactive"]
  end

  @doc """
  Get the resource module for a given type key.
  """
  def get_resource_by_type(type) do
    case Enum.find(@supported_types, fn {_, key, _} -> key == type end) do
      {_, _, resource} -> resource
      nil -> Invoice
    end
  end

  @doc """
  Load documents with pagination support.

  ## Options
    * `:offset` - Number of records to skip (default: 0)
    * `:limit` - Number of records to return (default: 20)
    * `:search` - Search term for full-text search
    * `:source` - Filter by source system
    * `:status` - Filter by status
    * `:date_from` - Filter by start date
    * `:date_to` - Filter by end date
    * `:sort_by` - Sort field (default: :inserted_at)
    * `:sort_order` - Sort direction (default: :desc)
  """
  def load_documents(tenant, type, opts \\ []) do
    resource = get_resource_by_type(type)
    offset = Keyword.get(opts, :offset, 0)
    limit = Keyword.get(opts, :limit, 20)
    search = Keyword.get(opts, :search)
    source = Keyword.get(opts, :source)
    status = Keyword.get(opts, :status)
    date_from = Keyword.get(opts, :date_from)
    date_to = Keyword.get(opts, :date_to)
    import_job_id = Keyword.get(opts, :import_job_id)
    sort_by = Keyword.get(opts, :sort_by, :inserted_at)
    sort_order = Keyword.get(opts, :sort_order, :desc)

    query =
      resource
      |> Query.for_read(:read)
      |> Query.filter(tenant_id: tenant.id)
      |> maybe_filter_source(source, resource)
      |> maybe_filter_status(status, resource)
      |> maybe_filter_search(search, resource)
      |> maybe_filter_date_from(date_from, resource)
      |> maybe_filter_date_to(date_to, resource)
      |> maybe_filter_import_job_id(import_job_id, resource)
      |> Query.sort([{sort_by, sort_order}])
      |> Query.offset(offset)
      |> Query.limit(limit)

    docs_from_ash = Ash.read!(query, tenant: tenant.id)
    Enum.map(docs_from_ash, &normalize_doc/1)
  end

  @doc """
  Count total documents matching filters.
  """
  def count_documents(tenant, type, opts \\ []) do
    resource = get_resource_by_type(type)
    search = Keyword.get(opts, :search)
    source = Keyword.get(opts, :source)
    status = Keyword.get(opts, :status)
    date_from = Keyword.get(opts, :date_from)
    date_to = Keyword.get(opts, :date_to)
    import_job_id = Keyword.get(opts, :import_job_id)

    query =
      resource
      |> Query.for_read(:read)
      |> Query.filter(tenant_id: tenant.id)
      |> maybe_filter_source(source, resource)
      |> maybe_filter_status(status, resource)
      |> maybe_filter_search(search, resource)
      |> maybe_filter_date_from(date_from, resource)
      |> maybe_filter_date_to(date_to, resource)
      |> maybe_filter_import_job_id(import_job_id, resource)

    Ash.count!(query, tenant: tenant.id)
  end

  # Filter helpers
  defp maybe_filter_source(query, nil, _resource), do: query
  defp maybe_filter_source(query, "", _resource), do: query

  defp maybe_filter_source(query, source, resource) do
    if has_field?(resource, :source_system) do
      Query.filter(query, source_system: source)
    else
      query
    end
  end

  defp maybe_filter_status(query, nil, _resource), do: query
  defp maybe_filter_status(query, "", _resource), do: query

  defp maybe_filter_status(query, status, resource) do
    cond do
      has_field?(resource, :approval_status) ->
        Query.filter(query, approval_status: status)

      has_field?(resource, :status) ->
        Query.filter(query, status: status)

      true ->
        query
    end
  end

  defp maybe_filter_search(query, nil, _resource), do: query
  defp maybe_filter_search(query, "", _resource), do: query

  defp maybe_filter_search(query, search, resource) do
    search_term = "%#{search}%"

    cond do
      has_field?(resource, :document_number) and has_field?(resource, :source_id) ->
        Query.filter(query, contains(document_number, ^search) or contains(source_id, ^search))

      has_field?(resource, :name) ->
        Query.filter(query, contains(name, ^search))

      has_field?(resource, :source_id) ->
        Query.filter(query, contains(source_id, ^search_term))

      true ->
        query
    end
  end

  defp maybe_filter_date_from(query, nil, _resource), do: query
  defp maybe_filter_date_from(query, "", _resource), do: query

  defp maybe_filter_date_from(query, date_str, resource) do
    case Date.from_iso8601(date_str) do
      {:ok, date} ->
        datetime = DateTime.new!(date, ~T[00:00:00], "Etc/UTC")

        cond do
          has_field?(resource, :recorded_at) ->
            Query.filter(query, recorded_at >= ^datetime)

          has_field?(resource, :occurred_at) ->
            Query.filter(query, occurred_at >= ^datetime)

          has_field?(resource, :inserted_at) ->
            Query.filter(query, inserted_at >= ^datetime)

          true ->
            query
        end

      {:error, _} ->
        query
    end
  end

  defp maybe_filter_date_to(query, nil, _resource), do: query
  defp maybe_filter_date_to(query, "", _resource), do: query

  defp maybe_filter_date_to(query, date_str, resource) do
    case Date.from_iso8601(date_str) do
      {:ok, date} ->
        datetime = DateTime.new!(date, ~T[23:59:59], "Etc/UTC")

        cond do
          has_field?(resource, :recorded_at) ->
            Query.filter(query, recorded_at <= ^datetime)

          has_field?(resource, :occurred_at) ->
            Query.filter(query, occurred_at <= ^datetime)

          has_field?(resource, :inserted_at) ->
            Query.filter(query, inserted_at <= ^datetime)

          true ->
            query
        end

      {:error, _} ->
        query
    end
  end

  defp maybe_filter_import_job_id(query, nil, _resource), do: query
  defp maybe_filter_import_job_id(query, "", _resource), do: query

  defp maybe_filter_import_job_id(query, import_job_id, resource) do
    if has_field?(resource, :metadata) do
      Query.filter(
        query,
        metadata["import_job_id"] == ^import_job_id
      )
    else
      query
    end
  end

  defp has_field?(resource, field) do
    resource
    |> ResourceInfo.attributes()
    |> Enum.any?(&(&1.name == field))
  end

  # Generic normalize_doc using config
  defp normalize_doc(doc) do
    resource = doc.__struct__

    case Map.get(@type_config_map, resource) do
      nil ->
        # Fallback for unknown types
        %{
          id: doc.id,
          tenant_id: doc.tenant_id,
          resource: resource,
          display_id: Map.get(doc, :source_id, "Unknown"),
          type: "Document",
          type_key: "document",
          source: Map.get(doc, :source_system, "unknown"),
          timestamp: Map.get(doc, :inserted_at),
          amount: nil,
          currency: nil,
          status: nil
        }

      config ->
        %{
          id: doc.id,
          tenant_id: doc.tenant_id,
          resource: resource,
          display_id: get_display_id(doc, config.display_id_fields),
          type: config.type,
          type_key: config.type_key,
          source: doc.source_system,
          timestamp: Map.get(doc, config.timestamp_field),
          amount: get_amount(doc, config.amount_field),
          currency: Map.get(doc, :currency),
          status: get_status(doc, config.status_override)
        }
    end
  end

  defp get_display_id(doc, fields) do
    Enum.find_value(fields, "Unknown", fn field ->
      case Map.get(doc, field) do
        nil -> nil
        "" -> nil
        value -> value
      end
    end)
  end

  defp get_amount(_doc, nil), do: nil
  defp get_amount(doc, field), do: Map.get(doc, field)

  defp get_status(doc, nil) do
    Map.get(doc, :approval_status) || Map.get(doc, :status)
  end

  defp get_status(doc, :active_field),
    do: if(Map.get(doc, :active), do: "active", else: "inactive")

  defp get_status(_doc, static) when is_binary(static), do: static
end
