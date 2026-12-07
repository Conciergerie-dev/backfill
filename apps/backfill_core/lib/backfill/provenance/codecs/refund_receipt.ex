# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.RefundReceipt do
  @moduledoc """
  Versioned command, read-set, and write-set codec for RefundReceipts.

  The canonical source locator selects an unknown receipt. Once selected, the
  persisted UUID and exact current head are authoritative. Lines are keyed by a
  stable `line_key` or provider `line_ref`; position and display line number are
  never identity. GL references require tenant-authenticated `account_id` UUIDs,
  while account codes remain display-only.
  """

  alias Backfill.Provenance.PayloadDiff

  alias Backfill.Provenance.{
    CanonicalContent,
    Digest,
    HookExecutionEvidence,
    InvoiceLineIdentity
  }

  @behaviour Backfill.Provenance.ResourceCodec

  @codec "finance.refund_receipt"
  @authenticated_create_version 1
  @authenticated_update_version 2
  @authenticated_semantic_version 3
  @authenticated_tombstone_version 4
  @semantic_actions [:complete, :void, :delete]
  @locator_fields ~w(id source_id source_system connection_id)

  @header_fields ~w(
    id source_id source_system connection_id subsidiary_id document_number status reason memo
    refund_method currency total_amount subtotal tax_amount discount_amount document_date
    effective_date refund_date customer_id payment_id original_payment_currency charge_id
    deposit_to_account_id credit_memo_id balance_transaction_id fee_amount net_amount fee_details
    source_currency settlement_currency exchange_rate source_metadata billing_address
    shipping_address billing_state billing_country_code lines dimensions metadata
  )

  @line_fields ~w(
    line_number line_key line_ref line_type detail description amount currency quantity
    unit_amount sku product_id class_id location_id account_id account_code tax_code tax_amount
    taxable_amount tax_rate tax_status tax_exempt_reason discount_amount amount_includes_tax
    tax_details product payment_line_ref charge_line_ref dimensions metadata
  )

  @decimal_fields MapSet.new(~w(
    total_amount subtotal tax_amount discount_amount fee_amount net_amount exchange_rate amount
    quantity unit_amount taxable_amount tax_rate discount_percent basis_amount subtotal_amount
  ))
  @datetime_fields MapSet.new(~w(refund_date))
  @map_default_fields MapSet.new(~w(
    metadata dimensions product detail source_metadata billing_address shipping_address
  ))
  @list_default_fields MapSet.new(~w(lines tax_details fee_details))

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

  @doc "Returns the RefundReceipt semantic actions supported by this codec."
  @spec semantic_actions() :: [atom()]
  def semantic_actions, do: @semantic_actions

  @impl true
  def version(action, dependencies)

  def version(nil, %{"hook_execution" => %{"selection" => %{"action_type" => "create"}}}),
    do: @authenticated_create_version

  def version(nil, %{"hook_execution" => %{"selection" => %{"action_type" => "update"}}}),
    do: @authenticated_update_version

  def version(:complete, dependencies) when is_map(dependencies),
    do: @authenticated_semantic_version

  def version(action, dependencies)
      when action in [:void, :delete] and is_map(dependencies),
      do: @authenticated_tombstone_version

  def version(:destroy, dependencies) when is_map(dependencies) do
    raise ArgumentError, "refund_receipt_physical_destroy_forbidden"
  end

  def version(_action, _dependencies) do
    raise ArgumentError, "refund_receipt command requires authenticated dependencies"
  end

  @impl true
  def version(action, dependencies, nil), do: version(action, dependencies)

  def version(_action, _dependencies, _source_evidence) do
    raise ArgumentError, "refund_receipt command source evidence is not supported"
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
      raise ArgumentError, "refund_receipt command requires source_system and source_id"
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
      "dependency_digest" => dependencies["dependency_digest"]
    }

    command =
      if semantic_action,
        do: Map.put(command, "semantic_action", Atom.to_string(semantic_action)),
        else: command

    command =
      case Keyword.get(opts, :atomic_companion_evidence) do
        nil -> command
        evidence -> Map.put(command, "source_link_evidence", evidence)
      end

    case classify(command) do
      {:conflict_required, "refund_receipt_dependency_verification_required"} -> command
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
      {:conflict_required, "refund_receipt_dependency_verification_required"} -> candidate
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
      {:replayable, _state} -> candidate
    end
  end

  def retry_command!(codec_version, _command, _input_payload) do
    raise ArgumentError, "refund_receipt command codec version #{codec_version} is not retained"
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
          "dependency_digest" => dependency_digest
        } = command
      )
      when is_integer(codec_version) and is_binary(operation) and is_map(input_payload) and
             is_map(payload) and is_map(hook_execution) and is_map(entity_reads) and
             is_binary(dependency_digest) do
    with :ok <- validate_command_shape(command),
         :ok <- validate_payload(input_payload),
         :ok <- validate_payload(payload),
         :ok <- validate_base(base_replayability, base_line_identity),
         :ok <- validate_line_identity(Map.get(input_payload, "lines", [])),
         :ok <- validate_line_identity(Map.get(payload, "lines", [])),
         :ok <- validate_account_authority(input_payload),
         :ok <- validate_account_authority(payload),
         :ok <- validate_source_link_evidence(command),
         :ok <- validate_dependencies(command) do
      {:conflict_required, "refund_receipt_dependency_verification_required"}
    end
  end

  def classify(_command), do: {:unsupported, "refund_receipt_command_schema_unsupported"}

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

      {@authenticated_semantic_version, "replace", "complete", "update", "not_hook_capable"} ->
        :ok

      {@authenticated_tombstone_version, "void", "void", "update", "not_hook_capable"} ->
        :ok

      {@authenticated_tombstone_version, "tombstone", "delete", "update", "not_hook_capable"} ->
        :ok

      _other ->
        {:unsupported, "refund_receipt_command_schema_unsupported"}
    end
  end

  defp validate_payload(payload) do
    lines = Map.get(payload, "lines", [])

    cond do
      not string_keyed_subset?(payload, @header_fields) ->
        {:unsupported, "refund_receipt_header_schema_unsupported"}

      not is_list(lines) or not Enum.all?(lines, &is_map/1) ->
        {:unsupported, "refund_receipt_lines_schema_unsupported"}

      not Enum.all?(lines, &string_keyed_subset?(&1, @line_fields)) ->
        {:unsupported, "refund_receipt_line_schema_unsupported"}

      true ->
        :ok
    end
  end

  defp validate_account_authority(payload) do
    header_result =
      validate_account_reference(
        Map.get(payload, "deposit_to_account_id"),
        nil,
        "refund_receipt_deposit_account_id"
      )

    Enum.reduce_while(Map.get(payload, "lines", []), header_result, fn
      line, :ok ->
        detail = Map.get(line, "detail") || %{}
        account_id = Map.get(line, "account_id") || Map.get(detail, "account_id")
        account_code = Map.get(line, "account_code")

        case validate_account_reference(
               account_id,
               account_code,
               "refund_receipt_line_account_id"
             ) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end

      _line, error ->
        {:halt, error}
    end)
  end

  defp validate_source_link_evidence(%{"source_link_evidence" => evidence} = command)
       when is_map(evidence) do
    input_payload = command["input_payload"]
    payload = command["payload"]
    state = evidence["state"]

    with %{
           "source_document_id" => source_document_id,
           "source_document_type" => "sales_receipt",
           "target_locator" => target_locator,
           "tenant_id" => tenant_id
         } <- state,
         true <- evidence["kind"] == "refund_receipt_source_link_authority",
         true <- evidence["schema_version"] == 1,
         true <-
           evidence["digest"] ==
             Digest.component("refund-receipt-source-link-authority", state),
         true <- Ecto.UUID.cast(tenant_id) != :error,
         true <- Ecto.UUID.cast(source_document_id) != :error,
         true <- source_origin(input_payload) == {"sales_receipt", source_document_id},
         true <- source_origin(payload) == {"sales_receipt", source_document_id},
         true <- target_locator == target_locator!(input_payload),
         true <- target_locator == target_locator!(payload) do
      :ok
    else
      _invalid -> {:conflict_required, "refund_receipt_source_link_evidence_invalid"}
    end
  end

  defp validate_source_link_evidence(%{"source_link_evidence" => _invalid}),
    do: {:conflict_required, "refund_receipt_source_link_evidence_invalid"}

  defp validate_source_link_evidence(_command), do: :ok

  defp source_origin(payload) do
    metadata = Map.get(payload, "source_metadata") || %{}

    {
      Map.get(metadata, "origin_document_type"),
      Map.get(metadata, "origin_document_id")
    }
  end

  defp validate_account_reference(account_id, account_code, prefix) do
    cond do
      account_code not in [nil, ""] and account_id in [nil, ""] ->
        {:conflict_required, "#{prefix}_required"}

      account_id not in [nil, ""] and Ecto.UUID.cast(account_id) == :error ->
        {:conflict_required, "#{prefix}_invalid"}

      true ->
        :ok
    end
  end

  defp validate_dependencies(command) do
    dependencies = %{
      "entity_reads" => command["entity_reads"],
      "hook_execution" => command["hook_execution"]
    }

    with true <- valid_hook_execution?(command["hook_execution"]),
         true <- valid_entity_reads?(command["entity_reads"]),
         true <-
           command["dependency_digest"] ==
             Digest.component("refund-receipt-dependencies", dependencies) do
      :ok
    else
      false -> {:unsupported, "refund_receipt_dependency_evidence_invalid"}
    end
  end

  defp valid_hook_execution?(evidence) do
    HookExecutionEvidence.valid_evidence?(evidence) and
      get_in(evidence, ["selection", "entity_type"]) == "RefundReceipt" and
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
         %{"entity" => entity, "id" => id, "tenant_id" => tenant_id} = read,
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

  defp validate_base("unsupported", _identity),
    do: {:unsupported, "refund_receipt_base_schema_unsupported"}

  defp validate_base("account_id_required", _identity),
    do: {:conflict_required, "refund_receipt_base_account_id_required"}

  defp validate_base(_replayability, "missing"),
    do: {:conflict_required, "refund_receipt_base_line_key_missing"}

  defp validate_base(_replayability, "unstable"),
    do: {:conflict_required, "refund_receipt_base_line_key_unstable"}

  defp validate_base(_replayability, "duplicate"),
    do: {:conflict_required, "refund_receipt_base_line_key_duplicate"}

  defp validate_base(_replayability, _identity), do: :ok

  defp validate_line_identity(lines) do
    keys = Enum.map(lines, &Map.get(&1, "line_key"))

    cond do
      Enum.any?(keys, &(&1 in [nil, ""])) ->
        {:conflict_required, "refund_receipt_line_key_missing"}

      Enum.any?(keys, &InvoiceLineIdentity.unstable_ui_key?/1) ->
        {:conflict_required, "refund_receipt_line_key_unstable"}

      length(keys) != MapSet.size(MapSet.new(keys)) ->
        {:conflict_required, "refund_receipt_line_key_duplicate"}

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
        "dependency_digest" => dependency_digest
      } ->
        Map.merge(read_set, %{
          "hook_execution" => hook_execution,
          "entity_reads" => entity_reads,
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
    |> Map.update("deposit_to_account_id", nil, &normalize_uuid_reference/1)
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
    |> Map.update("source_metadata", %{}, &(&1 || %{}))
    |> Map.update("lines", [], &(&1 || []))
    |> Map.update("fee_details", [], &(&1 || []))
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
