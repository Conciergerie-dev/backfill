# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.Expense do
  @moduledoc """
  Versioned command, read-set, and write-set codec for canonical Expenses.

  Commands preserve origin-blind canonical business state. Hook-modified header
  fields are represented by the values accepted and cast by Ash, so equivalent
  JSON spellings do not create distinct canonical content. Write sets are exact
  deltas against the authenticated base and address lines only by normalized
  logical `line_key`; ordinal or content matching is never replay authority.
  """

  alias Backfill.Inbox.DocumentApproval
  alias Backfill.Provenance.{CanonicalContent, HookExecutionEvidence}
  alias Backfill.Provenance.PayloadDiff

  @behaviour Backfill.Provenance.ResourceCodec

  @codec "finance.expense"
  @version 1
  @semantic_version 2
  @delete_semantic_version 3
  @authenticated_version 4
  @authenticated_semantic_version 5
  @authenticated_delete_version 6
  @authenticated_document_review_version 7
  @locator_fields ~w(id source_id source_system connection_id)

  @header_fields ~w(
    id source_id source_system connection_id subsidiary_id amount currency tax_amount
    subtotal discount_amount total_amount expense_number approval_status document_date
    effective_date expense_date status transaction_type category description memo expense_account_id
    expense_account_code vendor_id vendor_name is_1099_eligible form_1099_type
    payment_method payment_method_type payment_method_details payment_account_id lines
    dimensions metadata
  )

  @line_fields ~w(
    line_number line_key line_type detail description amount quantity class_id location_id
    tax_code tax_amount taxable_amount tax_rate tax_status tax_exempt_reason
    amount_includes_tax expense_account_id expense_account_code tax_details dimensions metadata
  )

  @doc "Returns the registered Expense command codec version."
  @spec version() :: pos_integer()
  def version, do: @version

  @doc "Returns the canonical document type owned by this codec."
  @impl true
  def id, do: @codec

  @doc "Returns the canonical content-hash codec used by Expense versions."
  @impl true
  def content_hash_version, do: CanonicalContent.version()

  @doc "Returns every historical Expense command codec retained for retry and replay."
  @impl true
  def retained_versions,
    do: [
      @version,
      @semantic_version,
      @delete_semantic_version,
      @authenticated_version,
      @authenticated_semantic_version,
      @authenticated_delete_version,
      @authenticated_document_review_version
    ]

  @doc "Returns Expense codecs supported by the current Incident Rewind reconstructor."
  @impl true
  def replayable_versions,
    do: [
      @version,
      @authenticated_version,
      @authenticated_semantic_version,
      @authenticated_delete_version,
      @authenticated_document_review_version
    ]

  @doc "Returns Expense codec versions whose stored mutations require hook evidence."
  @impl true
  def authenticated_versions,
    do: [
      @authenticated_version,
      @authenticated_semantic_version,
      @authenticated_delete_version,
      @authenticated_document_review_version
    ]

  @doc "Returns the command codec selected for a replacement or semantic action."
  @impl true
  def version(nil, nil), do: @version
  def version(action, nil), do: semantic_version(action)

  def version(nil, runtime_dependencies) when is_map(runtime_dependencies),
    do: @authenticated_version

  def version(:delete, runtime_dependencies) when is_map(runtime_dependencies),
    do: @authenticated_delete_version

  def version(_action, runtime_dependencies) when is_map(runtime_dependencies),
    do: @authenticated_semantic_version

  @impl true
  def version(action, runtime_dependencies, nil), do: version(action, runtime_dependencies)

  def version(
        nil,
        runtime_dependencies,
        %{"kind" => "document_review_approval", "schema_version" => 1}
      )
      when is_map(runtime_dependencies),
      do: @authenticated_document_review_version

  def version(_action, _runtime_dependencies, _source_evidence) do
    raise ArgumentError, "expense command source evidence is not supported"
  end

  @doc "Returns the codec version used for semantic Expense actions."
  @spec semantic_version() :: pos_integer()
  def semantic_version, do: @semantic_version

  @doc "Returns the retained codec version for one semantic Expense action."
  @spec semantic_version(atom()) :: pos_integer()
  def semantic_version(:delete), do: @delete_semantic_version
  def semantic_version(_action), do: @semantic_version

  @doc "Builds the bounded canonical Expense replacement command."
  @impl true
  @spec build!(map(), map() | nil, keyword()) :: map()
  def build!(payload, base_payload \\ nil, opts \\ []) when is_map(payload) do
    input_payload = Keyword.get(opts, :input_payload, payload)
    semantic_action = Keyword.get(opts, :semantic_action)
    runtime_dependencies = Keyword.get(opts, :runtime_dependencies)
    source_evidence = Keyword.get(opts, :source_evidence)
    codec_version = version(semantic_action, runtime_dependencies, source_evidence)

    command = %{
      "codec" => @codec,
      "codec_version" => codec_version,
      "operation" => if(semantic_action == :delete, do: "tombstone", else: "replace"),
      "base_replayability" => base_replayability(base_payload),
      "base_line_identity" => line_identity(base_payload),
      "input_payload" => canonical_payload(input_payload),
      "payload" => payload |> CanonicalContent.strip_server_origin() |> normalize_line_keys()
    }

    command =
      if semantic_action,
        do: Map.put(command, "semantic_action", Atom.to_string(semantic_action)),
        else: command

    command =
      if runtime_dependencies,
        do: Map.put(command, "hook_execution", runtime_dependencies),
        else: command

    command =
      if source_evidence,
        do: Map.put(command, "source_evidence", source_evidence),
        else: command

    case classify(command) do
      {:unsupported, reason} -> raise ArgumentError, reason
      _classification -> command
    end
  end

  @doc "Rebuilds retry identity with the historical codec while preserving its effective result."
  @impl true
  @spec retry_command!(pos_integer(), map(), map()) :: map()
  def retry_command!(
        1,
        %{"codec" => @codec, "codec_version" => 1} = stored_command,
        input_payload
      )
      when is_map(input_payload) do
    candidate = Map.put(stored_command, "input_payload", canonical_payload(input_payload))

    case classify(candidate) do
      {:unsupported, reason} -> raise ArgumentError, reason
      _classification -> candidate
    end
  end

  def retry_command!(
        @authenticated_document_review_version,
        %{
          "codec" => @codec,
          "codec_version" => @authenticated_document_review_version,
          "hook_execution" => hook_execution,
          "source_evidence" => source_evidence
        } = stored_command,
        input_payload
      )
      when is_map(hook_execution) and is_map(source_evidence) and is_map(input_payload) do
    retry_authenticated_command(stored_command, input_payload)
  end

  def retry_command!(
        4,
        %{
          "codec" => @codec,
          "codec_version" => 4,
          "hook_execution" => hook_execution
        } = stored_command,
        input_payload
      )
      when is_map(hook_execution) and is_map(input_payload) do
    retry_authenticated_command(stored_command, input_payload)
  end

  def retry_command!(
        5,
        %{
          "codec" => @codec,
          "codec_version" => 5,
          "hook_execution" => hook_execution,
          "semantic_action" => semantic_action
        } = stored_command,
        input_payload
      )
      when is_map(hook_execution) and semantic_action in ~w(submit approve reject void categorize) and
             is_map(input_payload) do
    retry_authenticated_command(stored_command, input_payload)
  end

  def retry_command!(
        6,
        %{
          "codec" => @codec,
          "codec_version" => 6,
          "hook_execution" => hook_execution,
          "operation" => "tombstone",
          "semantic_action" => "delete"
        } = stored_command,
        input_payload
      )
      when is_map(hook_execution) and is_map(input_payload) do
    retry_authenticated_command(stored_command, input_payload)
  end

  def retry_command!(
        2,
        %{
          "codec" => @codec,
          "codec_version" => 2,
          "semantic_action" => semantic_action
        } = stored_command,
        input_payload
      )
      when semantic_action in ~w(submit approve reject void categorize) and is_map(input_payload) do
    candidate = Map.put(stored_command, "input_payload", canonical_payload(input_payload))

    case classify(candidate) do
      {:unsupported, reason} -> raise ArgumentError, reason
      _classification -> candidate
    end
  end

  def retry_command!(
        3,
        %{
          "codec" => @codec,
          "codec_version" => 3,
          "operation" => "tombstone",
          "semantic_action" => "delete"
        } = stored_command,
        input_payload
      )
      when is_map(input_payload) do
    candidate = Map.put(stored_command, "input_payload", canonical_payload(input_payload))

    case classify(candidate) do
      {:unsupported, reason} -> raise ArgumentError, reason
      _classification -> candidate
    end
  end

  def retry_command!(codec_version, _stored_command, _input_payload) do
    raise ArgumentError, "expense command codec version #{codec_version} is not retained"
  end

  @doc "Normalizes stable line identity without discarding presentation metadata."
  @impl true
  @spec normalize_payload(map()) :: map()
  def normalize_payload(payload) when is_map(payload), do: normalize_line_keys(payload)

  @doc "Returns the exact canonical submitted payload persisted in a command."
  @spec command_input_payload(map()) :: map()
  def command_input_payload(payload) when is_map(payload), do: canonical_payload(payload)

  @doc "Builds the stable source locator used before a document UUID exists."
  @impl true
  @spec target_locator!(map()) :: map()
  def target_locator!(payload) when is_map(payload) do
    source_system = Map.get(payload, "source_system")
    source_id = Map.get(payload, "source_id") || Map.get(payload, "id")

    if source_system in [nil, ""] or source_id in [nil, ""] do
      raise ArgumentError, "expense command requires source_system and source_id"
    end

    %{
      "connection_id" => Map.get(payload, "connection_id"),
      "source_system" => source_system,
      "source_id" => source_id
    }
  end

  @doc "Captures the exact document head read by the command."
  @impl true
  @spec read_set(map(), map() | nil, map()) :: map()
  def read_set(target_locator, head, command \\ %{})

  def read_set(target_locator, nil, command) do
    %{"document_head" => nil, "target_locator" => target_locator}
    |> maybe_put_hook_execution(command)
    |> maybe_put_source_evidence(command)
  end

  def read_set(target_locator, head, command) do
    %{
      "document_head" => %{
        "document_id" => head.document_id,
        "version_id" => head.id,
        "version_sequence" => head.version_sequence,
        "content_hash" => content_hash(head)
      },
      "target_locator" => target_locator
    }
    |> maybe_put_hook_execution(command)
    |> maybe_put_source_evidence(command)
  end

  @doc "Captures exact header and stable-line changes against the authenticated base."
  @impl true
  @spec write_set(map(), map() | nil) :: map()
  def write_set(%{"payload" => payload}, base_payload \\ nil) when is_map(payload) do
    current = normalize_string_map(payload)
    base = normalize_string_map(base_payload || %{})

    header_changes =
      current
      |> Map.drop(["lines" | @locator_fields])
      |> PayloadDiff.changed_paths(Map.drop(base, ["lines" | @locator_fields]), "")

    %{
      "header" => header_changes,
      "lines" => line_changes(Map.get(current, "lines", []), Map.get(base, "lines", []))
    }
  end

  @doc "Classifies a persisted Expense command for safe selective replay."
  @impl true
  @spec classify(map()) ::
          {:replayable, nil}
          | {:conflict_required, String.t()}
          | {:unsupported, String.t()}
  def classify(%{
        "codec" => @codec,
        "codec_version" => 1,
        "operation" => "replace",
        "base_replayability" => base_replayability,
        "base_line_identity" => base_line_identity,
        "input_payload" => input_payload,
        "payload" => payload
      })
      when is_map(input_payload) and is_map(payload) do
    lines = Map.get(payload, "lines", [])
    input_lines = Map.get(input_payload, "lines", [])

    with :ok <- validate_schema(input_payload, input_lines),
         :ok <- validate_schema(payload, lines),
         :ok <- validate_account_ids(payload, lines),
         :ok <- validate_base(base_replayability, base_line_identity),
         :ok <- validate_line_identity(lines) do
      {:replayable, nil}
    end
  end

  def classify(%{
        "codec" => @codec,
        "codec_version" => @authenticated_document_review_version,
        "operation" => "replace",
        "base_replayability" => base_replayability,
        "base_line_identity" => base_line_identity,
        "hook_execution" => hook_execution,
        "source_evidence" => source_evidence,
        "input_payload" => input_payload,
        "payload" => payload
      })
      when is_map(hook_execution) and is_map(source_evidence) and is_map(input_payload) and
             is_map(payload) do
    with true <-
           DocumentApproval.valid_command_source_evidence?(
             source_evidence,
             "expense",
             input_payload,
             payload,
             target_locator!(input_payload)
           ),
         true <- target_locator!(payload) == target_locator!(input_payload) do
      classify_authenticated(
        hook_execution,
        input_payload,
        payload,
        base_replayability,
        base_line_identity,
        "create",
        "before_save"
      )
    else
      false -> {:unsupported, "expense_document_review_evidence_invalid"}
    end
  end

  def classify(%{
        "codec" => @codec,
        "codec_version" => 4,
        "operation" => "replace",
        "base_replayability" => base_replayability,
        "base_line_identity" => base_line_identity,
        "hook_execution" => hook_execution,
        "input_payload" => input_payload,
        "payload" => payload
      })
      when is_map(hook_execution) and is_map(input_payload) and is_map(payload) do
    classify_authenticated(
      hook_execution,
      input_payload,
      payload,
      base_replayability,
      base_line_identity,
      "create",
      "before_save"
    )
  end

  def classify(%{
        "codec" => @codec,
        "codec_version" => 5,
        "operation" => "replace",
        "semantic_action" => semantic_action,
        "base_replayability" => base_replayability,
        "base_line_identity" => base_line_identity,
        "hook_execution" => hook_execution,
        "input_payload" => input_payload,
        "payload" => payload
      })
      when semantic_action in ~w(submit approve reject void categorize) and
             is_map(hook_execution) and is_map(input_payload) and is_map(payload) do
    classify_authenticated(
      hook_execution,
      input_payload,
      payload,
      base_replayability,
      base_line_identity,
      "update",
      "not_hook_capable"
    )
  end

  def classify(%{
        "codec" => @codec,
        "codec_version" => 6,
        "operation" => "tombstone",
        "semantic_action" => "delete",
        "base_replayability" => base_replayability,
        "base_line_identity" => base_line_identity,
        "hook_execution" => hook_execution,
        "input_payload" => input_payload,
        "payload" => payload
      })
      when is_map(hook_execution) and is_map(input_payload) and is_map(payload) do
    classify_authenticated(
      hook_execution,
      input_payload,
      payload,
      base_replayability,
      base_line_identity,
      "update",
      "not_hook_capable"
    )
  end

  def classify(%{
        "codec" => @codec,
        "codec_version" => 3,
        "operation" => "tombstone",
        "semantic_action" => "delete",
        "base_replayability" => base_replayability,
        "base_line_identity" => base_line_identity,
        "input_payload" => input_payload,
        "payload" => payload
      })
      when is_map(input_payload) and is_map(payload) do
    lines = Map.get(payload, "lines", [])
    input_lines = Map.get(input_payload, "lines", [])

    with :ok <- validate_schema(input_payload, input_lines),
         :ok <- validate_schema(payload, lines),
         :ok <- validate_account_ids(payload, lines),
         :ok <- validate_base(base_replayability, base_line_identity),
         :ok <- validate_line_identity(lines) do
      {:replayable, nil}
    end
  end

  def classify(%{
        "codec" => @codec,
        "codec_version" => 2,
        "operation" => "replace",
        "semantic_action" => semantic_action,
        "base_replayability" => base_replayability,
        "base_line_identity" => base_line_identity,
        "input_payload" => input_payload,
        "payload" => payload
      })
      when semantic_action in ~w(submit approve reject void categorize) and is_map(input_payload) and
             is_map(payload) do
    lines = Map.get(payload, "lines", [])
    input_lines = Map.get(input_payload, "lines", [])

    with :ok <- validate_schema(input_payload, input_lines),
         :ok <- validate_schema(payload, lines),
         :ok <- validate_account_ids(payload, lines),
         :ok <- validate_base(base_replayability, base_line_identity),
         :ok <- validate_line_identity(lines) do
      {:replayable, nil}
    end
  end

  def classify(_command), do: {:unsupported, "expense_command_schema_unsupported"}

  @doc "Returns a head's stored or legacy-recomputed canonical content hash."
  @impl true
  @spec content_hash(map()) :: String.t()
  def content_hash(%{canonical_content_hash: hash}) when is_binary(hash), do: hash

  def content_hash(%{document_type: document_type, payload: payload}) do
    CanonicalContent.hash(document_type, payload)
  end

  defp retry_authenticated_command(stored_command, input_payload) do
    candidate = Map.put(stored_command, "input_payload", canonical_payload(input_payload))

    case classify(candidate) do
      {:unsupported, reason} -> raise ArgumentError, reason
      _classification -> candidate
    end
  end

  defp classify_authenticated(
         hook_execution,
         input_payload,
         payload,
         base_replayability,
         base_line_identity,
         action_type,
         execution_surface
       ) do
    lines = Map.get(payload, "lines", [])
    input_lines = Map.get(input_payload, "lines", [])

    with true <- HookExecutionEvidence.valid_evidence?(hook_execution),
         :ok <- validate_hook_context(hook_execution, action_type, execution_surface),
         :ok <- validate_schema(input_payload, input_lines),
         :ok <- validate_schema(payload, lines),
         :ok <- validate_account_ids(payload, lines),
         :ok <- validate_base(base_replayability, base_line_identity),
         :ok <- validate_line_identity(lines) do
      {:conflict_required, "hook_execution_requires_read_verification"}
    else
      false -> {:unsupported, "hook_execution_evidence_invalid"}
      classification -> classification
    end
  end

  defp validate_hook_context(
         %{
           "selection" => %{
             "action_type" => action_type,
             "entity_type" => "Expense",
             "event" => "before_save",
             "execution_surface" => execution_surface
           }
         },
         action_type,
         execution_surface
       ),
       do: :ok

  defp validate_hook_context(_hook_execution, _action_type, _execution_surface),
    do: {:unsupported, "hook_execution_context_invalid"}

  defp maybe_put_hook_execution(read_set, %{"hook_execution" => hook_execution}),
    do: Map.put(read_set, "hook_execution", hook_execution)

  defp maybe_put_hook_execution(read_set, _command), do: read_set

  defp maybe_put_source_evidence(read_set, %{"source_evidence" => source_evidence}),
    do: Map.put(read_set, "source_evidence", source_evidence)

  defp maybe_put_source_evidence(read_set, _command), do: read_set

  defp line_changes(current_lines, base_lines) do
    current = index_lines(current_lines)
    base = index_lines(base_lines)

    current
    |> Map.keys()
    |> Kernel.++(Map.keys(base))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(&line_change(&1, Map.get(base, &1), Map.get(current, &1)))
  end

  defp line_change(line_key, nil, line),
    do: [%{"line_key" => line_key, "operation" => "add", "paths" => line_paths(line)}]

  defp line_change(line_key, _base_line, nil),
    do: [%{"line_key" => line_key, "operation" => "remove", "paths" => []}]

  defp line_change(line_key, base_line, line) do
    paths =
      line
      |> Map.drop(["line_key"])
      |> PayloadDiff.changed_paths(
        Map.drop(base_line, ["line_key"]),
        "/lines/#{escape_pointer(line_key)}"
      )

    if paths == [],
      do: [],
      else: [%{"line_key" => line_key, "operation" => "update", "paths" => paths}]
  end

  defp line_paths(line) do
    line
    |> Map.drop(["line_key"])
    |> Map.keys()
    |> Enum.sort()
    |> Enum.map(fn field ->
      %{
        "operation" => "set",
        "path" => "/lines/#{escape_pointer(map_value(line, "line_key"))}/#{escape_pointer(field)}"
      }
    end)
  end

  defp index_lines(lines) when is_list(lines) do
    Map.new(lines, fn line ->
      normalized = normalize_string_map(line)
      {normalize_line_key(Map.get(normalized, "line_key")), normalized}
    end)
  end

  defp index_lines(_lines), do: %{}

  defp line_identity(nil), do: "none"

  defp line_identity(payload) when is_map(payload) do
    lines = Map.get(payload, "lines", [])
    keys = Enum.map(lines, &(map_value(&1, "line_key") |> normalize_line_key()))

    cond do
      Enum.any?(keys, &is_nil/1) -> "missing"
      length(keys) != MapSet.size(MapSet.new(keys)) -> "duplicate"
      true -> "stable"
    end
  end

  defp base_replayability(nil), do: "none"

  defp base_replayability(payload) when is_map(payload) do
    lines = Map.get(payload, "lines", [])

    cond do
      not string_keyed_subset?(payload, @header_fields) ->
        "unsupported"

      not is_list(lines) or not Enum.all?(lines, &is_map/1) ->
        "unsupported"

      not Enum.all?(lines, &string_keyed_subset?(&1, @line_fields)) ->
        "unsupported"

      missing_account_id?(payload) or Enum.any?(lines, &missing_account_id?/1) ->
        "account_id_required"

      true ->
        "replayable"
    end
  end

  defp normalize_line_keys(payload) do
    Map.update(payload, "lines", [], fn lines -> Enum.map(lines, &normalize_payload_line/1) end)
  end

  defp canonical_payload(payload) do
    payload
    |> CanonicalContent.strip_server_origin()
    |> normalize_line_keys()
  end

  defp normalize_payload_line(line) do
    normalized = normalize_string_map(line)

    case normalize_line_key(Map.get(normalized, "line_key")) do
      nil -> normalized
      key -> Map.put(normalized, "line_key", key)
    end
  end

  defp validate_schema(payload, lines) do
    cond do
      not string_keyed_subset?(payload, @header_fields) ->
        {:unsupported, "expense_header_schema_unsupported"}

      not is_list(lines) or not Enum.all?(lines, &is_map/1) ->
        {:unsupported, "expense_lines_schema_unsupported"}

      not Enum.all?(lines, &string_keyed_subset?(&1, @line_fields)) ->
        {:unsupported, "expense_line_schema_unsupported"}

      true ->
        :ok
    end
  end

  defp validate_account_ids(payload, lines) do
    if missing_account_id?(payload) or Enum.any?(lines, &missing_account_id?/1),
      do: {:conflict_required, "expense_account_id_required"},
      else: :ok
  end

  defp validate_base("unsupported", _line_identity),
    do: {:unsupported, "expense_base_schema_unsupported"}

  defp validate_base("account_id_required", _line_identity),
    do: {:conflict_required, "expense_base_account_id_required"}

  defp validate_base(_replayability, "missing"),
    do: {:conflict_required, "expense_base_line_key_missing"}

  defp validate_base(_replayability, "duplicate"),
    do: {:conflict_required, "expense_base_line_key_duplicate"}

  defp validate_base(_replayability, _line_identity), do: :ok

  defp validate_line_identity(lines) do
    cond do
      Enum.any?(lines, &(normalize_line_key(map_value(&1, "line_key")) == nil)) ->
        {:conflict_required, "expense_line_key_missing"}

      duplicate_line_keys?(lines) ->
        {:conflict_required, "expense_line_key_duplicate"}

      true ->
        :ok
    end
  end

  defp normalize_string_map(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {to_string(key), value} end)
  end

  defp string_keyed_subset?(map, allowed) do
    Enum.all?(Map.keys(map), &(is_binary(&1) and &1 in allowed))
  end

  defp missing_account_id?(map) do
    map_value(map, "expense_account_code") not in [nil, ""] and
      map_value(map, "expense_account_id") in [nil, ""]
  end

  defp duplicate_line_keys?(lines) do
    keys = Enum.map(lines, &(map_value(&1, "line_key") |> normalize_line_key()))
    length(keys) != MapSet.size(MapSet.new(keys))
  end

  defp normalize_line_key(key) when is_binary(key) do
    case String.trim(key) do
      "" -> nil
      normalized -> normalized
    end
  end

  defp normalize_line_key(_key), do: nil

  defp map_value(map, key), do: Map.get(map, key)

  defp escape_pointer(value) do
    value
    |> to_string()
    |> String.replace("~", "~0")
    |> String.replace("/", "~1")
  end
end
