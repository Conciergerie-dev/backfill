# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.Invoice do
  @moduledoc """
  Versioned command, read-set, and write-set codec for canonical Invoices.

  Commands retain the accepted persisted header and line state. Invoice lines
  are addressed by a stable logical `line_key`, promoting a provider `line_ref`
  when necessary. List position, display `line_number`, generated UI `line_N`
  keys, content equality, and account codes are never line or account authority.
  """

  alias Backfill.Provenance.PayloadDiff

  alias Backfill.Provenance.{
    CanonicalContent,
    Digest,
    HookExecutionEvidence,
    InvoiceLineIdentity,
    OpeningBalanceOccurrence
  }

  alias Backfill.Inbox.DocumentApproval

  @behaviour Backfill.Provenance.ResourceCodec

  @codec "finance.invoice"
  @version 1
  @semantic_version 2
  @delete_semantic_version 3
  @authenticated_version 4
  @authenticated_semantic_version 5
  @authenticated_delete_version 6
  @authenticated_update_version 7
  @authenticated_recurring_version 8
  @authenticated_opening_balance_version 9
  @authenticated_document_review_version 10
  @semantic_actions [:submit, :approve, :reject, :void, :mark_paid, :update_balance]
  @semantic_action_names Enum.map(@semantic_actions, &Atom.to_string/1)
  @locator_fields ~w(id source_id source_system connection_id)

  @header_fields ~w(
    id source_id source_system connection_id subsidiary_id document_number currency
    total_amount subtotal tax_amount tax_behavior tax_details discount_amount
    discount_details shipping_amount shipping_details status approval_status payment_status
    submitted_at approved_at approved_by document_date effective_date issued_at due_at
    paid_at billing_period_start billing_period_end terms memo ship_method customer_id
    customer_name billing_address shipping_address billing_state billing_country_code
    customer transactions lines products dimensions metadata source_metadata subscription_id
    balance_transaction_id fee_amount net_amount source_currency settlement_currency
    exchange_rate connected_account_id application_fee_amount amount_paid balance_due
  )

  @line_fields ~w(
    line_number line_key line_ref line_type detail description amount currency quantity
    unit_amount sku product_id class_id location_id tax_code tax_amount taxable_amount
    tax_rate tax_status tax_exempt_reason discount_amount amount_includes_tax tax_details
    product order_line_ref fulfillment_line_ref billing_period_start billing_period_end
    subscription_item_id account_id account_code dimensions metadata
  )

  @doc "Returns the registered Invoice command codec version."
  @spec version() :: pos_integer()
  def version, do: @version

  @impl true
  def id, do: @codec

  @impl true
  def content_hash_version, do: CanonicalContent.version()

  @impl true
  def retained_versions,
    do: [
      @version,
      @semantic_version,
      @delete_semantic_version,
      @authenticated_version,
      @authenticated_semantic_version,
      @authenticated_delete_version,
      @authenticated_update_version,
      @authenticated_recurring_version,
      @authenticated_opening_balance_version,
      @authenticated_document_review_version
    ]

  @impl true
  def replayable_versions,
    do: [
      @version,
      @authenticated_version,
      @authenticated_semantic_version,
      @authenticated_delete_version,
      @authenticated_update_version,
      @authenticated_recurring_version,
      @authenticated_opening_balance_version,
      @authenticated_document_review_version
    ]

  @impl true
  def authenticated_versions,
    do: [
      @authenticated_version,
      @authenticated_semantic_version,
      @authenticated_delete_version,
      @authenticated_update_version,
      @authenticated_recurring_version,
      @authenticated_opening_balance_version,
      @authenticated_document_review_version
    ]

  @doc "Returns the semantic lifecycle actions owned by the Invoice codec."
  @spec semantic_actions() :: [atom()]
  def semantic_actions, do: @semantic_actions

  @impl true
  def version(nil, nil), do: @version
  def version(action, nil), do: semantic_version(action)

  def version(
        nil,
        %{"selection" => %{"action_type" => "update"}} = _runtime_dependencies
      ),
      do: @authenticated_update_version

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
        %{"kind" => "recurring_invoice_template", "schema_version" => 1}
      )
      when is_map(runtime_dependencies),
      do: @authenticated_recurring_version

  def version(
        nil,
        runtime_dependencies,
        %{"kind" => "opening_balance_command", "schema_version" => 1}
      )
      when is_map(runtime_dependencies),
      do: @authenticated_opening_balance_version

  def version(
        nil,
        runtime_dependencies,
        %{"kind" => "document_review_approval", "schema_version" => 1}
      )
      when is_map(runtime_dependencies),
      do: @authenticated_document_review_version

  def version(_action, _runtime_dependencies, _source_evidence) do
    raise ArgumentError, "invoice command source evidence is not supported"
  end

  @doc "Returns the retained codec version for one semantic Invoice action."
  @spec semantic_version(atom()) :: pos_integer()
  def semantic_version(:delete), do: @delete_semantic_version
  def semantic_version(_action), do: @semantic_version

  @impl true
  def build!(payload, base_payload \\ nil, opts \\ []) when is_map(payload) do
    input_payload = Keyword.get(opts, :input_payload, payload)
    semantic_action = Keyword.get(opts, :semantic_action)
    runtime_dependencies = Keyword.get(opts, :runtime_dependencies)
    source_evidence = Keyword.get(opts, :source_evidence)

    command = %{
      "codec" => @codec,
      "codec_version" => version(semantic_action, runtime_dependencies, source_evidence),
      "operation" => if(semantic_action == :delete, do: "tombstone", else: "replace"),
      "base_replayability" => base_replayability(base_payload),
      "base_line_identity" => line_identity(base_payload),
      "input_payload" => canonical_payload(input_payload),
      "payload" => canonical_payload(payload)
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
      {:conflict_required, "hook_execution_requires_read_verification"} -> command
      {:conflict_required, reason} -> raise ArgumentError, reason
      _classification -> command
    end
  end

  @impl true
  def retry_command!(
        codec_version,
        %{"codec" => @codec, "codec_version" => codec_version} = stored_command,
        input_payload
      )
      when codec_version in [
             @version,
             @semantic_version,
             @delete_semantic_version,
             @authenticated_version,
             @authenticated_semantic_version,
             @authenticated_delete_version,
             @authenticated_update_version,
             @authenticated_recurring_version,
             @authenticated_opening_balance_version,
             @authenticated_document_review_version
           ] and is_map(input_payload) do
    candidate = Map.put(stored_command, "input_payload", canonical_payload(input_payload))

    case classify(candidate) do
      {:unsupported, reason} -> raise ArgumentError, reason
      {:conflict_required, "hook_execution_requires_read_verification"} -> candidate
      {:conflict_required, reason} -> raise ArgumentError, reason
      _classification -> candidate
    end
  end

  def retry_command!(codec_version, _stored_command, _input_payload) do
    raise ArgumentError, "invoice command codec version #{codec_version} is not retained"
  end

  @impl true
  def normalize_payload(payload) when is_map(payload) do
    payload
    |> normalize_string_map()
    |> normalize_line_keys()
  end

  @doc "Returns the exact canonical submitted payload persisted in a command."
  @spec command_input_payload(map()) :: map()
  def command_input_payload(payload) when is_map(payload), do: canonical_payload(payload)

  @impl true
  def target_locator!(payload) when is_map(payload) do
    source_system = Map.get(payload, "source_system")
    source_id = Map.get(payload, "source_id") || Map.get(payload, "id")

    if source_system in [nil, ""] or source_id in [nil, ""] do
      raise ArgumentError, "invoice command requires source_system and source_id"
    end

    %{
      "connection_id" => Map.get(payload, "connection_id"),
      "source_system" => source_system,
      "source_id" => source_id
    }
  end

  @impl true
  def read_set(target_locator, head, command \\ %{})

  def read_set(target_locator, nil, command) do
    %{"document_head" => nil, "target_locator" => target_locator}
    |> maybe_put_hook_execution(command)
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
  end

  @impl true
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

  @impl true
  def classify(
        %{
          "codec" => @codec,
          "codec_version" => codec_version,
          "operation" => operation,
          "base_replayability" => base_replayability,
          "base_line_identity" => base_line_identity,
          "input_payload" => input_payload,
          "payload" => payload
        } = command
      )
      when is_integer(codec_version) and is_binary(operation) and is_map(input_payload) and
             is_map(payload) do
    lines = Map.get(payload, "lines", [])
    input_lines = Map.get(input_payload, "lines", [])

    with :ok <- validate_command_shape(command),
         :ok <- validate_schema(input_payload, input_lines),
         :ok <- validate_schema(payload, lines),
         :ok <- validate_account_ids(payload, lines),
         :ok <- validate_base(base_replayability, base_line_identity),
         :ok <- validate_line_identity(lines),
         :ok <- validate_hook_execution(command) do
      if Map.has_key?(command, "hook_execution"),
        do: {:conflict_required, "hook_execution_requires_read_verification"},
        else: {:replayable, nil}
    end
  end

  def classify(_command), do: {:unsupported, "invoice_command_schema_unsupported"}

  @impl true
  def content_hash(%{canonical_content_hash: hash}) when is_binary(hash), do: hash

  def content_hash(%{document_type: document_type, payload: payload}) do
    CanonicalContent.hash(document_type, payload)
  end

  defp validate_command_shape(
         %{
           "codec_version" => version,
           "operation" => "replace",
           "hook_execution" => _hook_execution
         } = command
       )
       when version in [
              @authenticated_recurring_version,
              @authenticated_opening_balance_version
            ] do
    if is_nil(Map.get(command, "semantic_action")),
      do: :ok,
      else: {:unsupported, "invoice_command_schema_unsupported"}
  end

  defp validate_command_shape(%{"codec_version" => version})
       when version in [
              @authenticated_recurring_version,
              @authenticated_opening_balance_version
            ],
       do: {:unsupported, "invoice_command_schema_unsupported"}

  defp validate_command_shape(command) do
    shape =
      {
        command["codec_version"],
        command["operation"],
        command["semantic_action"]
      }

    if Map.has_key?(command, "hook_execution") do
      validate_authenticated_shape(shape)
    else
      validate_unauthenticated_shape(shape)
    end
  end

  defp validate_unauthenticated_shape(shape) do
    case shape do
      {@version, "replace", nil} ->
        :ok

      {@semantic_version, "replace", action} when action in @semantic_action_names ->
        :ok

      {@delete_semantic_version, "tombstone", "delete"} ->
        :ok

      _other ->
        {:unsupported, "invoice_command_schema_unsupported"}
    end
  end

  defp validate_authenticated_shape(shape) do
    case shape do
      {@authenticated_version, "replace", nil} ->
        :ok

      {@authenticated_update_version, "replace", nil} ->
        :ok

      {@authenticated_document_review_version, "replace", nil} ->
        :ok

      {@authenticated_semantic_version, "replace", action}
      when action in @semantic_action_names ->
        :ok

      {@authenticated_delete_version, "tombstone", "delete"} ->
        :ok

      _other ->
        {:unsupported, "invoice_command_schema_unsupported"}
    end
  end

  defp validate_hook_execution(%{
         "codec_version" => @authenticated_version,
         "hook_execution" => evidence
       }) do
    validate_hook_context(evidence, "create", "before_save")
  end

  defp validate_hook_execution(%{
         "codec_version" => @authenticated_document_review_version,
         "hook_execution" => evidence,
         "source_evidence" => source_evidence,
         "input_payload" => input_payload,
         "payload" => payload
       }) do
    with :ok <- validate_hook_context(evidence, "create", "before_save"),
         true <-
           DocumentApproval.valid_command_source_evidence?(
             source_evidence,
             "invoice",
             input_payload,
             payload,
             target_locator!(input_payload)
           ),
         true <- target_locator!(payload) == target_locator!(input_payload) do
      :ok
    else
      false -> {:unsupported, "invoice_document_review_evidence_invalid"}
      {:unsupported, _reason} = error -> error
    end
  end

  defp validate_hook_execution(%{
         "codec_version" => @authenticated_update_version,
         "hook_execution" => evidence
       }) do
    validate_hook_context(evidence, "update", "before_save")
  end

  defp validate_hook_execution(%{
         "codec_version" => @authenticated_recurring_version,
         "hook_execution" => evidence,
         "source_evidence" => %{
           "digest" => digest,
           "digest_codec_version" => 1,
           "kind" => "recurring_invoice_template",
           "schema_version" => 1,
           "state" => state
         }
       })
       when is_binary(digest) and is_map(state) do
    with :ok <- validate_hook_context(evidence, "create", "before_save"),
         true <-
           digest == Digest.component("recurring-invoice-template-state", state) do
      :ok
    else
      false -> {:unsupported, "recurring_invoice_source_evidence_invalid"}
      {:unsupported, _reason} = error -> error
    end
  end

  defp validate_hook_execution(%{
         "codec_version" => @authenticated_opening_balance_version,
         "hook_execution" => evidence,
         "source_evidence" => source_evidence
       }) do
    with :ok <- validate_hook_context(evidence, "create", "before_save"),
         true <- OpeningBalanceOccurrence.valid_source_evidence?(source_evidence),
         true <- get_in(source_evidence, ["state", "resource"]) == "invoice" do
      :ok
    else
      false -> {:unsupported, "opening_balance_source_evidence_invalid"}
      {:unsupported, _reason} = error -> error
    end
  end

  defp validate_hook_execution(%{
         "codec_version" => version,
         "hook_execution" => evidence
       })
       when version in [@authenticated_semantic_version, @authenticated_delete_version] do
    validate_hook_context(evidence, "update", "not_hook_capable")
  end

  defp validate_hook_execution(%{"codec_version" => version})
       when version in [@version, @semantic_version, @delete_semantic_version],
       do: :ok

  defp validate_hook_execution(_command),
    do: {:unsupported, "hook_execution_evidence_invalid"}

  defp validate_hook_context(evidence, action_type, execution_surface) do
    with true <- HookExecutionEvidence.valid_evidence?(evidence),
         %{
           "selection" => %{
             "action_type" => ^action_type,
             "entity_type" => "Invoice",
             "event" => "before_save",
             "execution_surface" => ^execution_surface
           }
         } <- evidence do
      :ok
    else
      false -> {:unsupported, "hook_execution_evidence_invalid"}
      _mismatch -> {:unsupported, "hook_execution_context_invalid"}
    end
  end

  defp maybe_put_hook_execution(
         read_set,
         %{"hook_execution" => hook_execution} = command
       ),
       do:
         read_set
         |> Map.put("hook_execution", hook_execution)
         |> maybe_put_source_evidence(command)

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
      normalized = normalize_payload_line(line)
      {InvoiceLineIdentity.normalize_key(Map.get(normalized, "line_key")), normalized}
    end)
  end

  defp index_lines(_lines), do: %{}

  defp line_identity(nil), do: "none"

  defp line_identity(payload) when is_map(payload) do
    keys =
      payload
      |> Map.get("lines", [])
      |> Enum.map(fn line ->
        line
        |> normalize_payload_line()
        |> Map.get("line_key")
        |> InvoiceLineIdentity.normalize_key()
      end)

    cond do
      Enum.any?(keys, &is_nil/1) -> "missing"
      Enum.any?(keys, &InvoiceLineIdentity.unstable_ui_key?/1) -> "unstable"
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

      Enum.any?(lines, &missing_account_id?/1) ->
        "account_id_required"

      true ->
        "replayable"
    end
  end

  defp canonical_payload(payload) do
    payload
    |> normalize_string_map()
    |> CanonicalContent.strip_server_origin()
    |> normalize_line_keys()
  end

  defp normalize_line_keys(payload) do
    Map.update(payload, "lines", [], fn lines -> Enum.map(lines, &normalize_payload_line/1) end)
  end

  defp normalize_payload_line(line) do
    normalized = normalize_string_map(line)

    stable_key =
      InvoiceLineIdentity.stable_key(
        Map.get(normalized, "line_key"),
        Map.get(normalized, "line_ref")
      )

    if stable_key, do: Map.put(normalized, "line_key", stable_key), else: normalized
  end

  defp validate_schema(payload, lines) do
    cond do
      not string_keyed_subset?(payload, @header_fields) ->
        {:unsupported, "invoice_header_schema_unsupported"}

      not is_list(lines) or not Enum.all?(lines, &is_map/1) ->
        {:unsupported, "invoice_lines_schema_unsupported"}

      not Enum.all?(lines, &string_keyed_subset?(&1, @line_fields)) ->
        {:unsupported, "invoice_line_schema_unsupported"}

      true ->
        :ok
    end
  end

  defp validate_account_ids(_payload, lines) do
    if Enum.any?(lines, &missing_account_id?/1),
      do: {:conflict_required, "invoice_account_id_required"},
      else: :ok
  end

  defp validate_base("unsupported", _line_identity),
    do: {:unsupported, "invoice_base_schema_unsupported"}

  defp validate_base("account_id_required", _line_identity),
    do: {:conflict_required, "invoice_base_account_id_required"}

  defp validate_base(_replayability, "missing"),
    do: {:conflict_required, "invoice_base_line_key_missing"}

  defp validate_base(_replayability, "unstable"),
    do: {:conflict_required, "invoice_base_line_key_unstable"}

  defp validate_base(_replayability, "duplicate"),
    do: {:conflict_required, "invoice_base_line_key_duplicate"}

  defp validate_base(_replayability, _line_identity), do: :ok

  defp validate_line_identity(lines) do
    keys =
      Enum.map(lines, fn line ->
        line
        |> normalize_payload_line()
        |> Map.get("line_key")
        |> InvoiceLineIdentity.normalize_key()
      end)

    cond do
      Enum.any?(keys, &is_nil/1) ->
        {:conflict_required, "invoice_line_key_missing"}

      Enum.any?(keys, &InvoiceLineIdentity.unstable_ui_key?/1) ->
        {:conflict_required, "invoice_line_key_unstable"}

      length(keys) != MapSet.size(MapSet.new(keys)) ->
        {:conflict_required, "invoice_line_key_duplicate"}

      true ->
        :ok
    end
  end

  defp normalize_string_map(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {to_string(key), normalize_value(value)} end)
  end

  defp normalize_value(%Decimal{} = value), do: Decimal.to_string(value, :normal)
  defp normalize_value(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp normalize_value(%NaiveDateTime{} = value), do: NaiveDateTime.to_iso8601(value)
  defp normalize_value(%Date{} = value), do: Date.to_iso8601(value)
  defp normalize_value(%Time{} = value), do: Time.to_iso8601(value)

  defp normalize_value(%{__struct__: _} = value),
    do: value |> Map.from_struct() |> normalize_value()

  defp normalize_value(value) when is_map(value), do: normalize_string_map(value)
  defp normalize_value(value) when is_list(value), do: Enum.map(value, &normalize_value/1)
  defp normalize_value(nil), do: nil
  defp normalize_value(true), do: true
  defp normalize_value(false), do: false
  defp normalize_value(value) when is_atom(value), do: Atom.to_string(value)
  defp normalize_value(value), do: value

  defp string_keyed_subset?(map, allowed) do
    Enum.all?(Map.keys(map), &(is_binary(&1) and &1 in allowed))
  end

  defp missing_account_id?(map) do
    map_value(map, "account_code") not in [nil, ""] and
      map_value(map, "account_id") in [nil, ""]
  end

  defp map_value(map, key), do: Map.get(map, key)

  defp escape_pointer(value) do
    value
    |> to_string()
    |> String.replace("~", "~0")
    |> String.replace("/", "~1")
  end
end
