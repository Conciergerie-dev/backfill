# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.IncidentRewind.AffectedScopeFence do
  @moduledoc """
  Models a write fence for affected Expense documents and their global dependencies.

  The contract binds one immutable Incident Rewind scope, exact current Expense
  heads, and configuration/period-lock dependencies. It models draining,
  compare-and-swap ownership replacement, activation after revalidation, repair
  permits, and fail-closed retention. The fence exists only in memory.
  GL posting paths do not consult it. A retained fence has no release transition.
  """

  alias Backfill.LedgerCI.CanonicalJSON

  @enforce_keys [
    :tenant_id,
    :incident_id,
    :scope_digest,
    :authority_digest,
    :binding_digest,
    :token,
    :owner_id,
    :state,
    :documents,
    :dependencies,
    :preexisting_permit_ids
  ]
  defstruct @enforce_keys ++ [retained_reason: nil]

  @type state :: :draining | :active | :retained
  @type t :: %__MODULE__{
          tenant_id: Ecto.UUID.t(),
          incident_id: Ecto.UUID.t(),
          scope_digest: String.t(),
          authority_digest: String.t(),
          binding_digest: String.t(),
          token: pos_integer(),
          owner_id: Ecto.UUID.t(),
          state: state(),
          documents: [map()],
          dependencies: [map()],
          preexisting_permit_ids: [Ecto.UUID.t()],
          retained_reason: String.t() | nil
        }

  @digest_regex ~r/\A[0-9a-f]{64}\z/
  @document_type "finance.expense"
  @dependency_kinds ~w(configuration period_lock)

  @doc "Builds one canonical, order-independent draining fence."
  @spec new(map()) :: {:ok, t()} | {:error, atom()}
  def new(attrs) when is_map(attrs) do
    with {:ok, tenant_id} <- uuid(attrs, :tenant_id),
         {:ok, incident_id} <- uuid(attrs, :incident_id),
         {:ok, owner_id} <- uuid(attrs, :owner_id),
         {:ok, scope_digest} <- digest(attrs, :scope_digest),
         {:ok, authority_digest} <- digest(attrs, :authority_digest),
         {:ok, token} <- positive_integer(attrs, :token),
         {:ok, documents} <- normalize_documents(Map.get(attrs, :documents), tenant_id),
         {:ok, dependencies} <- normalize_dependencies(Map.get(attrs, :dependencies), tenant_id),
         {:ok, permits} <- normalize_permits(Map.get(attrs, :preexisting_permit_ids, [])) do
      binding = %{
        "codec" => "incident-rewind-affected-scope-fence-v1",
        "tenant_id" => tenant_id,
        "incident_id" => incident_id,
        "scope_digest" => scope_digest,
        "authority_digest" => authority_digest,
        "documents" => documents,
        "dependencies" => dependencies
      }

      {:ok,
       %__MODULE__{
         tenant_id: tenant_id,
         incident_id: incident_id,
         scope_digest: scope_digest,
         authority_digest: authority_digest,
         binding_digest: CanonicalJSON.sha256(binding),
         token: token,
         owner_id: owner_id,
         state: :draining,
         documents: documents,
         dependencies: dependencies,
         preexisting_permit_ids: permits
       }}
    end
  end

  @doc "Drains one permit under the current owner token. Missing permits are idempotent."
  @spec drain_permit(t(), Ecto.UUID.t(), pos_integer()) :: {:ok, t()} | {:error, atom()}
  def drain_permit(%__MODULE__{state: :draining} = fence, permit_id, expected_token) do
    with :ok <- require_token(fence, expected_token),
         {:ok, permit_id} <- cast_uuid(permit_id) do
      {:ok,
       %{fence | preexisting_permit_ids: List.delete(fence.preexisting_permit_ids, permit_id)}}
    end
  end

  def drain_permit(%__MODULE__{}, _permit_id, _expected_token),
    do: {:error, :fence_not_draining}

  @doc "Activates only after permits drain and all immutable heads/dependencies revalidate."
  @spec activate(t(), pos_integer(), map()) :: {:ok, t()} | {:error, atom()}
  def activate(%__MODULE__{state: :draining} = fence, expected_token, current_scope) do
    with :ok <- require_token(fence, expected_token),
         true <- fence.preexisting_permit_ids == [] || {:error, :permits_not_drained},
         :ok <- revalidate(fence, current_scope) do
      {:ok, %{fence | state: :active}}
    end
  end

  def activate(%__MODULE__{}, _expected_token, _current_scope),
    do: {:error, :fence_not_draining}

  @doc "Replaces a crashed/stale owner and advances the monotonic token exactly once."
  @spec replace_owner(t(), pos_integer(), Ecto.UUID.t()) :: {:ok, t()} | {:error, atom()}
  def replace_owner(%__MODULE__{} = fence, expected_token, owner_id) do
    with :ok <- require_token(fence, expected_token),
         {:ok, owner_id} <- cast_uuid(owner_id) do
      {:ok, %{fence | token: expected_token + 1, owner_id: owner_id}}
    end
  end

  @doc "Moves an active fence to the terminal `:retained` state and records the reason."
  @spec retain(t(), pos_integer(), String.t()) :: {:ok, t()} | {:error, atom()}
  def retain(%__MODULE__{state: :active} = fence, expected_token, reason)
      when is_binary(reason) and byte_size(reason) > 0 do
    with :ok <- require_token(fence, expected_token) do
      {:ok, %{fence | state: :retained, retained_reason: reason}}
    end
  end

  def retain(%__MODULE__{}, _expected_token, _reason), do: {:error, :invalid_retention}

  @doc "Checks current heads and global dependency epochs against the immutable binding."
  @spec revalidate(t(), map()) :: :ok | {:error, atom()}
  def revalidate(%__MODULE__{} = fence, current_scope) when is_map(current_scope) do
    with {:ok, documents} <-
           normalize_documents(Map.get(current_scope, :documents), fence.tenant_id),
         {:ok, dependencies} <-
           normalize_dependencies(Map.get(current_scope, :dependencies), fence.tenant_id),
         true <- documents == fence.documents || {:error, :document_head_stale},
         true <- dependencies == fence.dependencies || {:error, :dependency_stale} do
      :ok
    end
  end

  @doc "Authorizes an exact affected-document write or leaves unrelated normal work writable."
  @spec authorize_document_write(t(), map()) :: :ok | {:error, atom()}
  def authorize_document_write(%__MODULE__{} = fence, request) when is_map(request) do
    with {:ok, {tenant_id, document_id, write_kind}} <- document_write_target(request) do
      repair? = write_kind == :incident_repair
      affected? = Enum.any?(fence.documents, &(&1["document_id"] == document_id))

      cond do
        tenant_id != fence.tenant_id ->
          :ok

        repair? and not affected? ->
          {:error, :repair_document_not_declared}

        not affected? ->
          :ok

        fence.state != :active ->
          {:error, :affected_document_fenced}

        repair_permit?(fence, request) ->
          :ok

        true ->
          {:error, :affected_document_fenced}
      end
    end
  end

  def authorize_document_write(%__MODULE__{}, _request),
    do: {:error, :invalid_write_request}

  @doc "Authorizes a tenant-global configuration or period-lock dependency write."
  @spec authorize_dependency_write(t(), map()) :: :ok | {:error, atom()}
  def authorize_dependency_write(%__MODULE__{} = fence, request) when is_map(request) do
    with {:ok, {tenant_id, dependency_kind, dependency_id, write_kind}} <-
           dependency_write_target(request) do
      repair? = write_kind == :incident_repair

      guarded? =
        Enum.any?(fence.dependencies, fn dependency ->
          dependency["kind"] == dependency_kind and
            dependency["dependency_id"] == dependency_id
        end)

      cond do
        tenant_id != fence.tenant_id -> :ok
        repair? and not guarded? -> {:error, :repair_dependency_not_declared}
        not guarded? -> :ok
        fence.state == :active and repair_permit?(fence, request) -> :ok
        true -> {:error, :global_dependency_fenced}
      end
    end
  end

  def authorize_dependency_write(%__MODULE__{}, _request),
    do: {:error, :invalid_write_request}

  defp repair_permit?(fence, request) do
    get(request, :kind) in [:incident_repair, "incident_repair"] and
      get(request, :incident_id) == fence.incident_id and
      get(request, :owner_id) == fence.owner_id and
      get(request, :fencing_token) == fence.token and
      get(request, :binding_digest) == fence.binding_digest
  end

  defp document_write_target(request) do
    with {:ok, tenant_id} <- request |> get(:tenant_id) |> cast_uuid(),
         {:ok, document_id} <- request |> get(:document_id) |> cast_uuid(),
         {:ok, write_kind} <- request |> get(:kind) |> write_kind() do
      {:ok, {tenant_id, document_id, write_kind}}
    else
      _error -> {:error, :invalid_write_request}
    end
  end

  defp dependency_write_target(request) do
    dependency_id = get(request, :dependency_id)

    with {:ok, tenant_id} <- request |> get(:tenant_id) |> cast_uuid(),
         {:ok, dependency_kind} <- request |> get(:dependency_kind) |> dependency_kind(),
         true <- is_binary(dependency_id) and dependency_id != "",
         {:ok, write_kind} <- request |> get(:kind) |> write_kind() do
      {:ok, {tenant_id, dependency_kind, dependency_id, write_kind}}
    else
      _error -> {:error, :invalid_write_request}
    end
  end

  defp dependency_kind(kind) when kind in [:configuration, "configuration"],
    do: {:ok, "configuration"}

  defp dependency_kind(kind) when kind in [:period_lock, "period_lock"],
    do: {:ok, "period_lock"}

  defp dependency_kind(_kind), do: {:error, :invalid_dependency_kind}

  defp write_kind(nil), do: {:ok, :normal}
  defp write_kind(kind) when kind in [:normal, "normal"], do: {:ok, :normal}

  defp write_kind(kind) when kind in [:incident_repair, "incident_repair"],
    do: {:ok, :incident_repair}

  defp write_kind(_kind), do: {:error, :invalid_write_kind}

  defp normalize_documents(documents, tenant_id) when is_list(documents) and documents != [] do
    documents
    |> Enum.reduce_while({:ok, []}, fn document, {:ok, acc} ->
      normalized = %{
        "tenant_id" => get(document, :tenant_id),
        "document_type" => get(document, :document_type),
        "document_id" => get(document, :document_id),
        "head_version_id" => get(document, :head_version_id),
        "head_content_hash" => get(document, :head_content_hash)
      }

      if valid_document?(normalized, tenant_id) do
        {:cont, {:ok, [normalized | acc]}}
      else
        {:halt, {:error, :invalid_document_member}}
      end
    end)
    |> case do
      {:ok, normalized} -> unique_sorted(normalized, &[&1["document_type"], &1["document_id"]])
      error -> error
    end
  end

  defp normalize_documents(_documents, _tenant_id), do: {:error, :documents_required}

  defp valid_document?(document, tenant_id) do
    document["tenant_id"] == tenant_id and document["document_type"] == @document_type and
      match?({:ok, _uuid}, cast_uuid(document["document_id"])) and
      match?({:ok, _uuid}, cast_uuid(document["head_version_id"])) and
      valid_digest?(document["head_content_hash"])
  end

  defp normalize_dependencies(dependencies, tenant_id)
       when is_list(dependencies) and dependencies != [] do
    dependencies
    |> Enum.reduce_while({:ok, []}, fn dependency, {:ok, acc} ->
      normalized = %{
        "tenant_id" => get(dependency, :tenant_id),
        "kind" => get(dependency, :kind) |> to_string(),
        "dependency_id" => get(dependency, :dependency_id),
        "epoch" => get(dependency, :epoch),
        "digest" => get(dependency, :digest)
      }

      if valid_dependency?(normalized, tenant_id) do
        {:cont, {:ok, [normalized | acc]}}
      else
        {:halt, {:error, :invalid_dependency}}
      end
    end)
    |> case do
      {:ok, normalized} -> unique_sorted(normalized, &[&1["kind"], &1["dependency_id"]])
      error -> error
    end
  end

  defp normalize_dependencies(_dependencies, _tenant_id),
    do: {:error, :dependencies_required}

  defp valid_dependency?(dependency, tenant_id) do
    dependency["tenant_id"] == tenant_id and dependency["kind"] in @dependency_kinds and
      is_binary(dependency["dependency_id"]) and dependency["dependency_id"] != "" and
      is_integer(dependency["epoch"]) and dependency["epoch"] >= 0 and
      valid_digest?(dependency["digest"])
  end

  defp normalize_permits(permits) when is_list(permits) do
    permits
    |> Enum.reduce_while({:ok, []}, fn permit, {:ok, acc} ->
      case cast_uuid(permit) do
        {:ok, permit} -> {:cont, {:ok, [permit | acc]}}
        {:error, _reason} -> {:halt, {:error, :invalid_preexisting_permit}}
      end
    end)
    |> case do
      {:ok, normalized} -> unique_sorted(normalized, & &1)
      error -> error
    end
  end

  defp normalize_permits(_permits), do: {:error, :invalid_preexisting_permit}

  defp unique_sorted(values, key_fun) do
    sorted = Enum.sort_by(values, key_fun)

    if Enum.uniq_by(sorted, key_fun) == sorted do
      {:ok, sorted}
    else
      {:error, :duplicate_scope_member}
    end
  end

  defp require_token(%__MODULE__{token: token}, token), do: :ok
  defp require_token(%__MODULE__{}, _expected), do: {:error, :stale_fencing_token}

  defp uuid(attrs, key) do
    attrs |> Map.get(key) |> cast_uuid()
  end

  defp cast_uuid(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, :invalid_uuid}
    end
  end

  defp digest(attrs, key) do
    case Map.get(attrs, key) do
      value when is_binary(value) ->
        if(valid_digest?(value), do: {:ok, value}, else: {:error, :invalid_digest})

      _value ->
        {:error, :invalid_digest}
    end
  end

  defp valid_digest?(value), do: is_binary(value) and Regex.match?(@digest_regex, value)

  defp positive_integer(attrs, key) do
    case Map.get(attrs, key) do
      value when is_integer(value) and value > 0 -> {:ok, value}
      _value -> {:error, :invalid_fencing_token}
    end
  end

  defp get(map, key) when is_map(map), do: Map.get(map, key, Map.get(map, Atom.to_string(key)))
end
