# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.LinesPersistence do
  @moduledoc """
  Shared helper for persisting DocumentLine rows from plain line-item maps.

  Used by LiveViews, factories, and reactors that need to write line items
  to the normalized `document_lines` table.
  """

  alias Ash
  alias Ash.Changeset
  alias Backfill.Repo
  alias Backfill.Resources.DocumentLine
  alias Backfill.Resources.Finance.Lookups

  require Ash.Query

  @doc """
  Persists a list of line-item maps as DocumentLine rows for a given version.

  Each line map should have string keys matching the fields expected by
  DocumentLine's `:from_canonical_line` action (e.g. `"amount"`, `"description"`,
  `"line_number"`, etc.).

  Returns `{:ok, [%DocumentLine{}, ...]}` or `{:error, reason}`.
  """
  def persist_lines(tenant_id, document_id, version_id, lines, opts \\ []) do
    authorize? = Keyword.get(opts, :authorize?, true)
    actor = Keyword.get(opts, :actor)

    Repo.transaction(fn ->
      Repo.put_tenant(to_string(tenant_id))

      changeset_opts = if actor, do: [actor: actor], else: []

      create_opts = [tenant: tenant_id, authorize?: authorize?]
      create_opts = if actor, do: Keyword.put(create_opts, :actor, actor), else: create_opts

      persist_context = {tenant_id, document_id, version_id, changeset_opts, create_opts}

      normalized_lines =
        lines
        |> List.wrap()
        |> Enum.with_index(1)
        |> Enum.map(fn {line, idx} ->
          line
          |> Map.put_new(:line_number, idx)
          |> Map.put_new("line_number", idx)
        end)

      with {:ok, resolved_lines} <- Lookups.resolve_line_segments(tenant_id, normalized_lines),
           :ok <- delete_lines_for_version(version_id, tenant_id),
           {:ok, persisted_lines} <- persist_resolved_lines(resolved_lines, persist_context) do
        persisted_lines
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, persisted_lines} -> {:ok, persisted_lines}
      {:error, reason} -> {:error, reason}
    end
  end

  defp persist_resolved_lines(lines, persist_context) do
    Enum.reduce_while(lines, {:ok, []}, &persist_next_line(&1, &2, persist_context))
  end

  defp persist_next_line(line, {:ok, inserted}, persist_context) do
    case persist_line(line, persist_context) do
      {:ok, doc_line} -> {:cont, {:ok, [doc_line | inserted]}}
      {:error, reason} -> {:halt, {:error, reason}}
    end
  end

  defp persist_line(line, {tenant_id, document_id, version_id, changeset_opts, create_opts}) do
    attrs = %{
      tenant_id: tenant_id,
      document_id: document_id,
      version_id: version_id,
      line: line
    }

    DocumentLine
    |> Changeset.new()
    |> Changeset.set_arguments(attrs)
    |> Changeset.for_create(:from_canonical_line, %{}, changeset_opts)
    |> Ash.create(create_opts)
  end

  @doc """
  Loads DocumentLine rows for a document by finding its latest version.

  Returns a list of maps suitable for the LineItemsEditor component,
  with string keys.
  """
  def load_lines_for_document(document_id, tenant_id) do
    alias Backfill.Resources.CanonicalVersion

    with {:ok, version} when not is_nil(version) <-
           CanonicalVersion
           |> Ash.Query.for_read(:get_latest_for_document, %{document_id: document_id})
           |> Ash.read_one(tenant: tenant_id, authorize?: false),
         {:ok, lines} <-
           DocumentLine
           |> Ash.Query.for_read(:read)
           |> Ash.Query.filter(version_id == ^version.id)
           |> Ash.Query.sort(line_number: :asc)
           |> Ash.read(tenant: tenant_id, authorize?: false) do
      {:ok, lines}
    else
      {:ok, nil} -> {:ok, []}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Copies DocumentLine rows from the previous version to a new version.

  Looks up the new version's `parent_version_id` and copies lines from that
  parent. Used by status-change actions (approve, submit, etc.) that create
  a new CanonicalVersion but should carry forward the existing line items.
  """
  def copy_lines_to_version(document_id, new_version_id, tenant_id) do
    alias Backfill.Resources.CanonicalVersion

    case Ash.get(CanonicalVersion, new_version_id, tenant: tenant_id, authorize?: false) do
      {:ok, nil} ->
        {:ok, []}

      {:ok, %{parent_version_id: nil}} ->
        {:ok, []}

      {:ok, %{parent_version_id: parent_id}} ->
        case load_lines_for_version(parent_id, tenant_id) do
          {:ok, []} ->
            {:ok, []}

          {:ok, lines} ->
            line_maps =
              Enum.map(lines, fn line ->
                dims = line.dimensions || %{}

                %{
                  line_number: line.line_number,
                  line_key: line.line_key,
                  line_type: line.line_type,
                  description: line.description,
                  amount: line.amount,
                  quantity: line.quantity,
                  unit_amount: dims["unit_amount"],
                  product_id: dims["product_id"],
                  line_ref: dims["line_ref"],
                  source_line_ref: dims["source_line_ref"],
                  class_id: dims["class_id"],
                  location_id: dims["location_id"],
                  received_quantity: dims["received_quantity"],
                  billed_quantity: dims["billed_quantity"],
                  dimensions: dims,
                  customer_id: dims["customer_id"],
                  metadata: dims["metadata"] || %{}
                }
              end)

            persist_lines(tenant_id, document_id, new_version_id, line_maps, authorize?: false)

          {:error, reason} ->
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Loads DocumentLine rows for a specific version ID.
  """
  def load_lines_for_version(version_id, tenant_id) do
    DocumentLine
    |> Ash.Query.for_read(:read)
    |> Ash.Query.filter(version_id == ^version_id)
    |> Ash.Query.sort(line_number: :asc)
    |> Ash.read(tenant: tenant_id, authorize?: false)
  end

  @doc """
  Deletes all DocumentLine rows for a given version.
  Useful before re-persisting lines on update.
  """
  def delete_lines_for_version(version_id, tenant_id) do
    case DocumentLine
         |> Ash.Query.for_read(:read)
         |> Ash.Query.filter(version_id == ^version_id)
         |> Ash.read(tenant: tenant_id, authorize?: false) do
      {:ok, lines} ->
        Enum.each(lines, fn line ->
          Ash.destroy!(line, tenant: tenant_id, authorize?: false)
        end)

        :ok

      {:error, reason} ->
        {:error, reason}
    end
  end
end
