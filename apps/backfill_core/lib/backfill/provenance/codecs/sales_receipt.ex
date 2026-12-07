# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.SalesReceipt do
  @moduledoc """
  Versioned command, read-set, and write-set codec for canonical SalesReceipts.

  The command retains the accepted persisted root and posting fields. Lines use
  stable logical `line_key` identity and accounts use UUID `account_id`
  authority. Position, display number, account code, and content equality are
  never identity. Ordinary commands are restricted to unlinked receipts;
  bank-linked automation remains in its shared bank host.
  """

  alias Backfill.Provenance.PayloadDiff

  alias Backfill.Provenance.{
    CanonicalContent,
    Digest,
    HookExecutionEvidence,
    InvoiceLineIdentity
  }

  @behaviour Backfill.Provenance.ResourceCodec

  @codec "finance.sales_receipt"
  @authenticated_create_version 1
  @authenticated_update_version 2
  @authenticated_semantic_version 3
  @authenticated_tombstone_version 4
  @semantic_actions [:submit, :approve, :reject, :void, :delete]
  @locator_fields ~w(id source_id source_system connection_id)

  @header_fields ~w(
    id source_id source_system connection_id subsidiary_id receipt_number document_number status
    approval_status submitted_at approved_at approved_by memo category currency amount total_amount
    subtotal tax_amount discount_amount payment_method document_date effective_date receipt_date
    sales_rep_id ship_method customer_id customer_name customer revenue_account_id
    revenue_account_code deposit_to_account_id deposit_to_account_code bank_transaction_id
    location_id register_id billing_address shipping_address billing_state billing_country_code
    lines dimensions metadata
  )

  @line_fields ~w(
    line_number line_key line_ref line_type detail description amount currency quantity
    unit_amount sku product_id class_id location_id account_id account_code tax_code tax_amount
    taxable_amount tax_rate tax_status tax_exempt_reason discount_amount amount_includes_tax
    tax_details product dimensions metadata
  )

  @decimal_fields MapSet.new(~w(
    total_amount subtotal tax_amount discount_amount amount quantity unit_amount taxable_amount
    tax_rate rate basis_amount discount_percent subtotal_amount
  ))
  @datetime_fields MapSet.new(~w(
    submitted_at approved_at
  ))
  @map_default_fields MapSet.new(~w(
    metadata dimensions product billing_address shipping_address customer detail
  ))
  @list_default_fields MapSet.new(~w(lines tax_details))

  @impl true
  def id, do: @codec

  @impl true
  def content_hash_version, do: CanonicalContent.version()

  @impl true
  def retained_versions,
    do: [
      @authenticated_create_version,
      @authenticated_update_version,
      @authenticated_semantic_version,
      @authenticated_tombstone_version
    ]

  @impl true
  def replayable_versions, do: retained_versions()

  @impl true
  def authenticated_versions, do: retained_versions()

  @doc "Returns the SalesReceipt semantic actions supported by this codec."
  @spec semantic_actions() :: [atom()]
  def semantic_actions, do: @semantic_actions

  @impl true
  def version(action, dependencies)

  def version(nil, %{"hook_execution" => %{"selection" => %{"action_type" => "create"}}}),
    do: @authenticated_create_version

  def version(nil, %{"hook_execution" => %{"selection" => %{"action_type" => "update"}}}),
    do: @authenticated_update_version

  def version(action, dependencies)
      when action in [:void, :delete] and is_map(dependencies),
      do: @authenticated_tombstone_version

  def version(action, dependencies)
      when action in [:submit, :approve, :reject] and is_map(dependencies),
      do: @authenticated_semantic_version

  def version(:destroy, dependencies) when is_map(dependencies) do
    raise ArgumentError, "sales_receipt_physical_destroy_forbidden"
  end

  def version(_action, _dependencies) do
    raise ArgumentError, "sales_receipt command requires authenticated dependencies"
  end

  @impl true
  def version(action, dependencies, nil), do: version(action, dependencies)

  def version(_action, _dependencies, _source_evidence) do
    raise ArgumentError, "sales_receipt command source evidence is not supported"
  end

  @impl true
  def normalize_payload(payload) when is_map(payload) do
    payload
    |> normalize_string_map()
    |> normalize_header_uuids()
    |> normalize_line_keys()
    |> put_defaults()
  end

  @impl true
  def target_locator!(payload) when is_map(payload) do
    source_system = Map.get(payload, "source_system")
    source_id = Map.get(payload, "source_id") || Map.get(payload, "id")

    if source_system in [nil, ""] or source_id in [nil, ""] do
      raise ArgumentError, "sales_receipt command requires source_system and source_id"
    end

    %{
      "connection_id" => Map.get(payload, "connection_id"),
      "source_system" => source_system,
      "source_id" => source_id
    }
  end

  @impl true
  def content_hash(%{canonical_content_hash: hash}) when is_binary(hash), do: hash

  def content_hash(%{document_type: document_type, payload: payload}) do
    CanonicalContent.hash(document_type, normalize_payload(payload))
  end

  @impl true
  def build!(payload, base_payload \\ nil, opts \\ []) when is_map(payload) do
    input_payload = Keyword.get(opts, :input_payload, payload)
    semantic_action = Keyword.get(opts, :semantic_action)
    dependencies = Keyword.get(opts, :runtime_dependencies)
    codec_version = version(semantic_action, dependencies, Keyword.get(opts, :source_evidence))

    command = %{
      "codec" => @codec,
      "codec_version" => codec_version,
      "operation" => command_operation(semantic_action),
      "base_replayability" => base_replayability(base_payload),
      "base_line_identity" => line_identity(base_payload),
      "input_payload" => canonical_payload(input_payload),
      "payload" => canonical_payload(payload),
      "hook_execution" => dependencies["hook_execution"],
      "entity_reads" => dependencies["entity_reads"],
      "bank_linkage" => dependencies["bank_linkage"],
      "dependency_digest" => dependencies["dependency_digest"]
    }

    command =
      if semantic_action,
        do: Map.put(command, "semantic_action", Atom.to_string(semantic_action)),
        else: command

    case classify(command) do
      {:conflict_required, "sales_receipt_dependency_verification_required"} -> command
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
      {:replayable, _state} -> command
    end
  end

  @impl true
  def retry_command!(
        codec_version,
        %{"codec" => @codec, "codec_version" => codec_version} = command,
        input_payload
      )
      when codec_version in [
             @authenticated_create_version,
             @authenticated_update_version,
             @authenticated_semantic_version,
             @authenticated_tombstone_version
           ] and is_map(input_payload) do
    candidate = Map.put(command, "input_payload", canonical_payload(input_payload))

    case classify(candidate) do
      {:conflict_required, "sales_receipt_dependency_verification_required"} -> candidate
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
      {:replayable, _state} -> candidate
    end
  end

  def retry_command!(codec_version, _command, _input_payload) do
    raise ArgumentError, "sales_receipt command codec version #{codec_version} is not retained"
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
          "payload" => payload,
          "hook_execution" => hook_execution,
          "entity_reads" => entity_reads,
          "bank_linkage" => bank_linkage,
          "dependency_digest" => dependency_digest
        } = command
      )
      when is_integer(codec_version) and is_binary(operation) and is_map(input_payload) and
             is_map(payload) and is_map(hook_execution) and is_map(entity_reads) and
             is_map(bank_linkage) and is_binary(dependency_digest) do
    with :ok <- validate_command_shape(command),
         :ok <- validate_payload(input_payload),
         :ok <- validate_payload(payload),
         :ok <- validate_base(base_replayability, base_line_identity),
         :ok <- validate_line_identity(Map.get(input_payload, "lines", [])),
         :ok <- validate_line_identity(Map.get(payload, "lines", [])),
         :ok <- validate_account_authority(input_payload),
         :ok <- validate_account_authority(payload),
         :ok <- validate_dependencies(command) do
      {:conflict_required, "sales_receipt_dependency_verification_required"}
    end
  end

  def classify(_command), do: {:unsupported, "sales_receipt_command_schema_unsupported"}

  @impl true
  def read_set(target_locator, head, command \\ %{}) do
    document_head =
      case head do
        nil ->
          nil

        version ->
          %{
            "document_id" => version.document_id,
            "version_id" => version.id,
            "version_sequence" => version.version_sequence,
            "content_hash" => content_hash(version)
          }
      end

    %{
      "document_head" => document_head,
      "target_locator" => target_locator
    }
    |> put_dependencies(command)
  end

  @impl true
  def write_set(%{"payload" => payload}, base_payload \\ nil) when is_map(payload) do
    current = normalize_payload(payload)
    base = normalize_payload(base_payload || %{})

    %{
      "header" =>
        current
        |> Map.drop(["lines" | @locator_fields])
        |> PayloadDiff.changed_paths(Map.drop(base, ["lines" | @locator_fields]), ""),
      "lines" =>
        PayloadDiff.line_changes(Map.get(current, "lines", []), Map.get(base, "lines", []))
    }
  end

  defp validate_command_shape(command) do
    shape = {
      command["codec_version"],
      command["operation"],
      command["semantic_action"],
      get_in(command, ["hook_execution", "selection", "action_type"]),
      get_in(command, ["hook_execution", "selection", "execution_surface"])
    }

    case shape do
      {@authenticated_create_version, "replace", nil, "create", "before_save"} ->
        :ok

      {@authenticated_update_version, "replace", nil, "update", "before_save"} ->
        :ok

      {@authenticated_semantic_version, "replace", action, "update", "not_hook_capable"}
      when action in ~w(submit approve reject) ->
        :ok

      {@authenticated_tombstone_version, "void", "void", "update", "not_hook_capable"} ->
        :ok

      {@authenticated_tombstone_version, "tombstone", "delete", "update", "not_hook_capable"} ->
        :ok

      _other ->
        {:unsupported, "sales_receipt_command_schema_unsupported"}
    end
  end

  defp validate_payload(payload) do
    lines = Map.get(payload, "lines", [])

    cond do
      not string_keyed_subset?(payload, @header_fields) ->
        {:unsupported, "sales_receipt_header_schema_unsupported"}

      not is_list(lines) or not Enum.all?(lines, &is_map/1) ->
        {:unsupported, "sales_receipt_lines_schema_unsupported"}

      not Enum.all?(lines, &string_keyed_subset?(&1, @line_fields)) ->
        {:unsupported, "sales_receipt_line_schema_unsupported"}

      true ->
        :ok
    end
  end

  defp validate_account_authority(payload) do
    account_references =
      [
        {Map.get(payload, "revenue_account_id"), Map.get(payload, "revenue_account_code")},
        {Map.get(payload, "deposit_to_account_id"), Map.get(payload, "deposit_to_account_code")}
        | payload
          |> Map.get("lines", [])
          |> Enum.flat_map(fn line ->
            [
              {Map.get(line, "account_id"), Map.get(line, "account_code")},
              {get_in(line, ["detail", "account_id"]), get_in(line, ["detail", "account_code"])}
            ]
          end)
      ]

    Enum.reduce_while(account_references, :ok, fn {account_id, account_code}, :ok ->
      cond do
        account_code not in [nil, ""] and account_id in [nil, ""] ->
          {:halt, {:conflict_required, "sales_receipt_account_id_required"}}

        account_id not in [nil, ""] and Ecto.UUID.cast(account_id) == :error ->
          {:halt, {:conflict_required, "sales_receipt_account_id_invalid"}}

        true ->
          {:cont, :ok}
      end
    end)
  end

  defp validate_dependencies(command) do
    dependencies = %{
      "bank_linkage" => command["bank_linkage"],
      "entity_reads" => command["entity_reads"],
      "hook_execution" => command["hook_execution"]
    }

    with true <- valid_hook_execution?(command["hook_execution"]),
         true <- valid_entity_reads?(command["entity_reads"]),
         true <- valid_bank_linkage?(command["bank_linkage"]),
         true <-
           command["dependency_digest"] ==
             Digest.component("sales-receipt-dependencies", dependencies) do
      :ok
    else
      false -> {:unsupported, "sales_receipt_dependency_evidence_invalid"}
    end
  end

  defp valid_hook_execution?(evidence) do
    HookExecutionEvidence.valid_evidence?(evidence) and
      get_in(evidence, ["selection", "entity_type"]) == "SalesReceipt" and
      get_in(evidence, ["selection", "event"]) == "before_save"
  end

  defp valid_entity_reads?(%{
         "accounts" => accounts,
         "customer" => customer,
         "schema_version" => 1
       })
       when is_list(accounts) and (is_map(customer) or is_nil(customer)) do
    Enum.all?(accounts, &valid_entity_read?(&1, "account")) and
      (is_nil(customer) or valid_entity_read?(customer, "customer"))
  end

  defp valid_entity_reads?(_reads), do: false

  defp valid_entity_read?(
         %{
           "entity" => entity,
           "id" => id,
           "tenant_id" => tenant_id
         } = read,
         entity
       ) do
    Ecto.UUID.cast(id) != :error and Ecto.UUID.cast(tenant_id) != :error and
      valid_reference_domain?(read)
  end

  defp valid_entity_read?(_read, _entity), do: false

  defp valid_reference_domain?(%{"reference" => reference} = read)
       when reference in [nil, ""] do
    Map.get(read, "reference_domain") in [nil, ""]
  end

  defp valid_reference_domain?(%{"reference" => reference} = read) when is_binary(reference) do
    case Ecto.UUID.cast(reference) do
      {:ok, id} ->
        Map.get(read, "reference_domain") == "id" and Map.get(read, "id") == id

      :error ->
        Map.get(read, "reference_domain") == "source_locator" and
          Map.get(read, "source_id") == reference and
          is_binary(Map.get(read, "source_system"))
    end
  end

  defp valid_reference_domain?(read) do
    Map.get(read, "reference") == nil and Map.get(read, "reference_domain") in [nil, ""]
  end

  defp valid_bank_linkage?(%{
         "authority" => "ordinary_unlinked_only",
         "bank_transaction_id" => nil,
         "schema_version" => 1
       }),
       do: true

  defp valid_bank_linkage?(_linkage), do: false

  defp validate_base("unsupported", _identity),
    do: {:unsupported, "sales_receipt_base_schema_unsupported"}

  defp validate_base("account_id_required", _identity),
    do: {:conflict_required, "sales_receipt_base_account_id_required"}

  defp validate_base(_replayability, "missing"),
    do: {:conflict_required, "sales_receipt_base_line_key_missing"}

  defp validate_base(_replayability, "unstable"),
    do: {:conflict_required, "sales_receipt_base_line_key_unstable"}

  defp validate_base(_replayability, "duplicate"),
    do: {:conflict_required, "sales_receipt_base_line_key_duplicate"}

  defp validate_base(_replayability, _identity), do: :ok

  defp validate_line_identity(lines) do
    keys = Enum.map(lines, &Map.get(&1, "line_key"))

    cond do
      Enum.any?(keys, &(&1 in [nil, ""])) ->
        {:conflict_required, "sales_receipt_line_key_missing"}

      Enum.any?(keys, &InvoiceLineIdentity.unstable_ui_key?/1) ->
        {:conflict_required, "sales_receipt_line_key_unstable"}

      length(keys) != MapSet.size(MapSet.new(keys)) ->
        {:conflict_required, "sales_receipt_line_key_duplicate"}

      true ->
        :ok
    end
  end

  defp base_replayability(nil), do: "none"

  defp base_replayability(payload) when is_map(payload) do
    normalized = normalize_payload(payload)
    lines = Map.get(normalized, "lines", [])

    cond do
      not string_keyed_subset?(normalized, @header_fields) ->
        "unsupported"

      not is_list(lines) or not Enum.all?(lines, &is_map/1) ->
        "unsupported"

      not Enum.all?(lines, &string_keyed_subset?(&1, @line_fields)) ->
        "unsupported"

      validate_account_authority(normalized) != :ok ->
        "account_id_required"

      true ->
        "replayable"
    end
  end

  defp line_identity(nil), do: "none"

  defp line_identity(payload) when is_map(payload) do
    keys =
      payload
      |> normalize_payload()
      |> Map.get("lines", [])
      |> Enum.map(&Map.get(&1, "line_key"))

    cond do
      Enum.any?(keys, &(&1 in [nil, ""])) -> "missing"
      Enum.any?(keys, &InvoiceLineIdentity.unstable_ui_key?/1) -> "unstable"
      length(keys) != MapSet.size(MapSet.new(keys)) -> "duplicate"
      true -> "stable"
    end
  end

  defp command_operation(:void), do: "void"
  defp command_operation(:delete), do: "tombstone"
  defp command_operation(_action), do: "replace"

  defp canonical_payload(payload) do
    payload
    |> normalize_payload()
    |> CanonicalContent.strip_server_origin()
  end

  defp put_dependencies(read_set, command) do
    case command do
      %{
        "hook_execution" => hook_execution,
        "entity_reads" => entity_reads,
        "bank_linkage" => bank_linkage,
        "dependency_digest" => dependency_digest
      } ->
        Map.merge(read_set, %{
          "hook_execution" => hook_execution,
          "entity_reads" => entity_reads,
          "bank_linkage" => bank_linkage,
          "dependency_digest" => dependency_digest
        })

      _command ->
        read_set
    end
  end

  defp normalize_line_keys(payload) do
    Map.update(payload, "lines", [], fn lines ->
      lines
      |> Enum.map(&normalize_line_identity/1)
      |> Enum.sort_by(&Map.get(&1, "line_key", ""))
    end)
  end

  defp normalize_line_identity(line) do
    normalized =
      line
      |> normalize_string_map()
      |> Map.update("account_id", nil, &normalize_uuid_reference/1)
      |> Map.update("detail", %{}, fn detail ->
        if is_map(detail),
          do: Map.update(detail, "account_id", nil, &normalize_uuid_reference/1),
          else: detail
      end)

    case InvoiceLineIdentity.stable_key(
           Map.get(normalized, "line_key"),
           Map.get(normalized, "line_ref")
         ) do
      nil -> normalized
      key -> Map.put(normalized, "line_key", key)
    end
  end

  defp normalize_header_uuids(payload) do
    payload
    |> Map.update("connection_id", nil, &normalize_uuid_reference/1)
    |> Map.update("customer_id", nil, &normalize_uuid_reference/1)
    |> Map.update("revenue_account_id", nil, &normalize_uuid_reference/1)
    |> Map.update("deposit_to_account_id", nil, &normalize_uuid_reference/1)
    |> Map.update("bank_transaction_id", nil, &normalize_uuid_reference/1)
  end

  defp normalize_uuid_reference(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, normalized} -> normalized
      :error -> value
    end
  end

  defp normalize_uuid_reference(value), do: value

  defp put_defaults(payload) do
    payload
    |> Map.update("metadata", %{}, &(&1 || %{}))
    |> Map.update("dimensions", %{}, &(&1 || %{}))
    |> Map.update("lines", [], &(&1 || []))
  end

  defp normalize_string_map(map) when is_map(map) do
    Map.new(map, fn {key, value} ->
      key = to_string(key)
      {key, normalize_value(key, value)}
    end)
  end

  defp normalize_value(key, nil) do
    cond do
      MapSet.member?(@map_default_fields, key) -> %{}
      MapSet.member?(@list_default_fields, key) -> []
      true -> nil
    end
  end

  defp normalize_value(key, %Decimal{} = value) do
    if MapSet.member?(@decimal_fields, key), do: normalized_decimal(value), else: value
  end

  defp normalize_value(key, value) when is_binary(value) do
    cond do
      MapSet.member?(@decimal_fields, key) ->
        case Decimal.cast(value) do
          {:ok, decimal} -> normalized_decimal(decimal)
          :error -> value
        end

      MapSet.member?(@datetime_fields, key) ->
        normalize_datetime(value)

      true ->
        value
    end
  end

  defp normalize_value(_key, %DateTime{} = value), do: normalize_datetime(value)

  defp normalize_value(_key, %NaiveDateTime{} = value) do
    value
    |> DateTime.from_naive!("Etc/UTC")
    |> normalize_datetime()
  end

  defp normalize_value(_key, %Date{} = value), do: Date.to_iso8601(value)
  defp normalize_value(_key, %Time{} = value), do: Time.to_iso8601(value)

  defp normalize_value(key, %{__struct__: _} = value),
    do: normalize_value(key, Map.from_struct(value))

  defp normalize_value(_key, value) when is_map(value), do: normalize_string_map(value)

  defp normalize_value(key, value) when is_list(value),
    do: Enum.map(value, &normalize_value(key, &1))

  defp normalize_value(key, value) when is_integer(value) or is_float(value) do
    if MapSet.member?(@decimal_fields, key) do
      case Decimal.cast(value) do
        {:ok, decimal} -> normalized_decimal(decimal)
        :error -> value
      end
    else
      value
    end
  end

  defp normalize_value(_key, value) when is_boolean(value), do: value
  defp normalize_value(_key, value) when is_atom(value), do: Atom.to_string(value)
  defp normalize_value(_key, value), do: value

  defp normalized_decimal(decimal),
    do: decimal |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp normalize_datetime(%DateTime{} = value) do
    microsecond = value.microsecond |> elem(0)
    value |> Map.put(:microsecond, {microsecond, 6}) |> DateTime.to_iso8601()
  end

  defp normalize_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> normalize_datetime(datetime)
      _invalid -> value
    end
  end

  defp string_keyed_subset?(map, allowed) do
    Enum.all?(Map.keys(map), &(is_binary(&1) and &1 in allowed))
  end
end
