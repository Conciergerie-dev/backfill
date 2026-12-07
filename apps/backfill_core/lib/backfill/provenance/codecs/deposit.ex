# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.Deposit do
  @moduledoc """
  Versioned command, read-set, and write-set codec for canonical Deposits.

  The command retains the accepted persisted root and posting fields. Lines use
  stable logical `line_key` identity and accounts use UUID `account_id`
  authority. Position, display number, account code, and content equality are
  never identity. A payment or sales-receipt assignment is identified by the
  Deposit line key and authenticated against the exact source document head.
  Ordinary commands are restricted to the unlinked Deposit host; connector,
  bank-automation, matcher, and replay hosts retain separate authority.
  """

  alias Backfill.Provenance.PayloadDiff

  alias Backfill.Provenance.{
    CanonicalContent,
    Digest,
    HookExecutionEvidence,
    InvoiceLineIdentity
  }

  @behaviour Backfill.Provenance.ResourceCodec

  @codec "finance.deposit"
  @authenticated_create_version 1
  @authenticated_update_version 2
  @authenticated_tombstone_version 3
  @semantic_actions [:void, :delete]
  @locator_fields ~w(id source_id source_system connection_id)

  @header_fields ~w(
    id source_id source_system connection_id subsidiary_id document_number status currency
    total_amount deposit_date memo deposit_to_account_id deposit_to_account_code cashback_amount
    cashback_account_id cashback_memo lines dimensions metadata
  )

  @line_fields ~w(
    line_number line_key line_ref source_document_type source_document_id source_document_number
    amount currency account_id account_code customer_id description payment_method check_number
    reference_number dimensions metadata
  )

  @decimal_fields MapSet.new(~w(total_amount cashback_amount amount))
  @date_fields MapSet.new(~w(deposit_date))
  @map_default_fields MapSet.new(~w(metadata dimensions))
  @list_default_fields MapSet.new(~w(lines))

  @impl true
  def id, do: @codec

  @impl true
  def content_hash_version, do: CanonicalContent.version()

  @impl true
  def retained_versions,
    do: [
      @authenticated_create_version,
      @authenticated_update_version,
      @authenticated_tombstone_version
    ]

  @impl true
  def replayable_versions, do: retained_versions()

  @impl true
  def authenticated_versions, do: retained_versions()

  @doc "Returns the Deposit semantic actions supported by this codec."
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

  def version(:destroy, dependencies) when is_map(dependencies) do
    raise ArgumentError, "deposit_physical_destroy_forbidden"
  end

  def version(_action, _dependencies) do
    raise ArgumentError, "deposit command requires authenticated dependencies"
  end

  @impl true
  def version(action, dependencies, nil), do: version(action, dependencies)

  def version(_action, _dependencies, _source_evidence) do
    raise ArgumentError, "deposit command source evidence is not supported"
  end

  @impl true
  def normalize_payload(payload) when is_map(payload) do
    payload
    |> normalize_string_map()
    |> normalize_line_alias()
    |> normalize_header_uuids()
    |> normalize_line_keys()
    |> put_defaults()
  end

  @impl true
  def target_locator!(payload) when is_map(payload) do
    source_system = Map.get(payload, "source_system")
    source_id = Map.get(payload, "source_id") || Map.get(payload, "id")

    if source_system in [nil, ""] or source_id in [nil, ""] do
      raise ArgumentError, "deposit command requires source_system and source_id"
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
      {:conflict_required, "deposit_dependency_verification_required"} -> command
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
             @authenticated_tombstone_version
           ] and is_map(input_payload) do
    candidate = Map.put(command, "input_payload", canonical_payload(input_payload))

    case classify(candidate) do
      {:conflict_required, "deposit_dependency_verification_required"} -> candidate
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
      {:replayable, _state} -> candidate
    end
  end

  def retry_command!(codec_version, _command, _input_payload) do
    raise ArgumentError, "deposit command codec version #{codec_version} is not retained"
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
         :ok <- validate_line_authority(input_payload),
         :ok <- validate_line_authority(payload),
         :ok <- validate_account_authority(input_payload),
         :ok <- validate_account_authority(payload),
         :ok <- validate_entity_authority(payload, entity_reads),
         :ok <- validate_dependencies(command) do
      {:conflict_required, "deposit_dependency_verification_required"}
    end
  end

  def classify(_command), do: {:unsupported, "deposit_command_schema_unsupported"}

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

      {@authenticated_tombstone_version, "void", "void", "update", "not_hook_capable"} ->
        :ok

      {@authenticated_tombstone_version, "tombstone", "delete", "update", "not_hook_capable"} ->
        :ok

      _other ->
        {:unsupported, "deposit_command_schema_unsupported"}
    end
  end

  defp validate_payload(payload) do
    lines = Map.get(payload, "lines", [])

    cond do
      not string_keyed_subset?(payload, @header_fields) ->
        {:unsupported, "deposit_header_schema_unsupported"}

      not is_list(lines) or not Enum.all?(lines, &is_map/1) ->
        {:unsupported, "deposit_lines_schema_unsupported"}

      not Enum.all?(lines, &string_keyed_subset?(&1, @line_fields)) ->
        {:unsupported, "deposit_line_schema_unsupported"}

      Map.get(payload, "status") not in ~w(pending deposited void) ->
        {:unsupported, "deposit_status_unsupported"}

      true ->
        :ok
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp validate_account_authority(payload) do
    deposit_account_id = Map.get(payload, "deposit_to_account_id")
    cashback_amount = decimal(Map.get(payload, "cashback_amount"))
    cashback_account_id = Map.get(payload, "cashback_account_id")

    account_references =
      [
        {deposit_account_id, Map.get(payload, "deposit_to_account_code")},
        {cashback_account_id, nil}
      ] ++
        Enum.map(Map.get(payload, "lines", []), fn line ->
          {Map.get(line, "account_id"), Map.get(line, "account_code")}
        end)

    cond do
      deposit_account_id in [nil, ""] ->
        {:conflict_required, "deposit_account_id_required"}

      Decimal.positive?(cashback_amount) and cashback_account_id in [nil, ""] ->
        {:conflict_required, "deposit_cashback_account_id_required"}

      true ->
        Enum.reduce_while(account_references, :ok, fn {account_id, account_code}, :ok ->
          # credo:disable-for-next-line Credo.Check.Refactor.Nesting
          cond do
            account_code not in [nil, ""] and account_id in [nil, ""] ->
              {:halt, {:conflict_required, "deposit_account_id_required"}}

            account_id not in [nil, ""] and Ecto.UUID.cast(account_id) == :error ->
              {:halt, {:conflict_required, "deposit_account_id_invalid"}}

            true ->
              {:cont, :ok}
          end
        end)
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp validate_line_authority(payload) do
    Enum.reduce_while(Map.get(payload, "lines", []), :ok, fn line, :ok ->
      type = Map.get(line, "source_document_type")
      source_document_id = Map.get(line, "source_document_id")
      account_id = Map.get(line, "account_id")
      customer_id = Map.get(line, "customer_id")

      result =
        cond do
          type not in ~w(payment sales_receipt other) ->
            {:conflict_required, "deposit_line_source_document_type_invalid"}

          type in ~w(payment sales_receipt) and source_document_id in [nil, ""] ->
            {:conflict_required, "deposit_line_source_document_id_required"}

          type in ~w(payment sales_receipt) and Ecto.UUID.cast(source_document_id) == :error ->
            {:conflict_required, "deposit_line_source_document_id_invalid"}

          type == "other" and account_id in [nil, ""] ->
            {:conflict_required, "deposit_line_account_id_required"}

          source_document_id not in [nil, ""] and type == "other" ->
            {:conflict_required, "deposit_line_source_document_type_invalid"}

          customer_id not in [nil, ""] and Ecto.UUID.cast(customer_id) == :error ->
            {:conflict_required, "deposit_line_customer_id_invalid"}

          true ->
            :ok
        end

      case result do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp validate_entity_authority(payload, entity_reads) do
    if valid_entity_reads?(entity_reads),
      do: compare_entity_authority(payload, entity_reads),
      else: {:unsupported, "deposit_dependency_evidence_invalid"}
  end

  defp compare_entity_authority(payload, entity_reads) do
    lines = Map.get(payload, "lines", [])

    cashback_account_id =
      if Decimal.positive?(decimal(Map.get(payload, "cashback_amount"))),
        do: Map.get(payload, "cashback_account_id"),
        else: nil

    expected_accounts =
      [
        Map.get(payload, "deposit_to_account_id"),
        cashback_account_id
        | Enum.map(lines, &Map.get(&1, "account_id"))
      ]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> MapSet.new()

    expected_customers =
      lines
      |> Enum.map(&Map.get(&1, "customer_id"))
      |> Enum.reject(&(&1 in [nil, ""]))
      |> MapSet.new()

    expected_source_documents =
      lines
      |> Enum.filter(&(Map.get(&1, "source_document_type") in ~w(payment sales_receipt)))
      |> MapSet.new(fn line ->
        {
          Map.get(line, "line_key"),
          Map.get(line, "source_document_type"),
          Map.get(line, "source_document_id")
        }
      end)

    actual_accounts =
      entity_reads
      |> Map.get("accounts", [])
      |> MapSet.new(&Map.get(&1, "id"))

    actual_customers =
      entity_reads
      |> Map.get("customers", [])
      |> MapSet.new(&Map.get(&1, "id"))

    actual_source_documents =
      entity_reads
      |> Map.get("source_documents", [])
      |> MapSet.new(fn read ->
        {Map.get(read, "assignment_id"), Map.get(read, "entity"), Map.get(read, "id")}
      end)

    if expected_accounts == actual_accounts and expected_customers == actual_customers and
         expected_source_documents == actual_source_documents,
       do: :ok,
       else: {:conflict_required, "deposit_entity_reads_mismatch"}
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
             Digest.component("deposit-dependencies", dependencies) do
      :ok
    else
      false -> {:unsupported, "deposit_dependency_evidence_invalid"}
    end
  end

  defp valid_hook_execution?(evidence) do
    HookExecutionEvidence.valid_evidence?(evidence) and
      get_in(evidence, ["selection", "entity_type"]) == "Deposit" and
      get_in(evidence, ["selection", "event"]) == "before_save"
  end

  defp valid_entity_reads?(%{
         "accounts" => accounts,
         "customers" => customers,
         "source_documents" => source_documents,
         "schema_version" => 1
       })
       when is_list(accounts) and is_list(customers) and is_list(source_documents) do
    Enum.all?(accounts, &valid_entity_read?(&1, "account")) and
      Enum.all?(customers, &valid_entity_read?(&1, "customer")) and
      Enum.all?(source_documents, &valid_source_document_read?/1) and
      single_tenant_reads?(accounts ++ customers ++ source_documents) and
      unique_reads?(accounts, &Map.get(&1, "id")) and
      unique_reads?(customers, &Map.get(&1, "id")) and
      unique_reads?(source_documents, fn read ->
        {Map.get(read, "assignment_id"), Map.get(read, "entity"), Map.get(read, "id")}
      end)
  end

  defp valid_entity_reads?(_reads), do: false

  defp valid_entity_read?(
         %{
           "entity" => entity,
           "id" => id,
           "source_id" => source_id,
           "source_system" => source_system,
           "tenant_id" => tenant_id
         } = read,
         entity
       ) do
    Enum.all?([source_id, source_system], &(is_binary(&1) and &1 != "")) and
      Ecto.UUID.cast(id) != :error and
      Ecto.UUID.cast(tenant_id) != :error and
      valid_reference_domain?(read)
  end

  defp valid_entity_read?(_read, _entity), do: false

  # Each conjunction is a required field of the immutable exact-head proof.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp valid_source_document_read?(%{
         "assignment_id" => assignment_id,
         "content_hash" => content_hash,
         "document_type" => document_type,
         "entity" => entity,
         "id" => id,
         "reference" => reference,
         "reference_domain" => "id",
         "source_id" => source_id,
         "source_system" => source_system,
         "tenant_id" => tenant_id,
         "version_id" => version_id,
         "version_sequence" => version_sequence
       }) do
    entity in ~w(payment sales_receipt) and
      document_type in [entity, "finance.#{entity}"] and
      Enum.all?([assignment_id, content_hash, source_id, source_system], fn value ->
        is_binary(value) and value != ""
      end) and byte_size(content_hash) == 64 and reference == id and
      Ecto.UUID.cast(id) != :error and Ecto.UUID.cast(tenant_id) != :error and
      Ecto.UUID.cast(version_id) != :error and is_integer(version_sequence) and
      version_sequence > 0
  end

  defp valid_source_document_read?(_read), do: false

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

  defp unique_reads?(reads, key_fun) do
    length(reads) == MapSet.size(MapSet.new(reads, key_fun))
  end

  defp single_tenant_reads?(reads) do
    reads
    |> MapSet.new(&Map.get(&1, "tenant_id"))
    |> MapSet.size()
    |> Kernel.==(1)
  end

  defp validate_base("unsupported", _identity),
    do: {:unsupported, "deposit_base_schema_unsupported"}

  defp validate_base("account_id_required", _identity),
    do: {:conflict_required, "deposit_base_account_id_required"}

  defp validate_base("line_authority_required", _identity),
    do: {:conflict_required, "deposit_base_line_authority_required"}

  defp validate_base(_replayability, "missing"),
    do: {:conflict_required, "deposit_base_line_key_missing"}

  defp validate_base(_replayability, "unstable"),
    do: {:conflict_required, "deposit_base_line_key_unstable"}

  defp validate_base(_replayability, "duplicate"),
    do: {:conflict_required, "deposit_base_line_key_duplicate"}

  defp validate_base(_replayability, _identity), do: :ok

  defp validate_line_identity(lines) do
    keys = Enum.map(lines, &Map.get(&1, "line_key"))

    cond do
      Enum.any?(keys, &(&1 in [nil, ""])) ->
        {:conflict_required, "deposit_line_key_missing"}

      Enum.any?(keys, &InvoiceLineIdentity.unstable_ui_key?/1) ->
        {:conflict_required, "deposit_line_key_unstable"}

      length(keys) != MapSet.size(MapSet.new(keys)) ->
        {:conflict_required, "deposit_line_key_duplicate"}

      true ->
        :ok
    end
  end

  defp base_replayability(nil), do: "none"

  defp base_replayability(payload) when is_map(payload) do
    normalized = normalize_payload(payload)

    cond do
      validate_payload(normalized) != :ok ->
        "unsupported"

      validate_line_authority(normalized) != :ok ->
        "line_authority_required"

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
      |> Map.update("customer_id", nil, &normalize_uuid_reference/1)
      |> Map.update("source_document_id", nil, &normalize_uuid_reference/1)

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
    |> Map.update("deposit_to_account_id", nil, &normalize_uuid_reference/1)
    |> Map.update("cashback_account_id", nil, &normalize_uuid_reference/1)
  end

  defp normalize_line_alias(payload) do
    case {Map.get(payload, "lines"), Map.pop(payload, "line_items")} do
      {lines, {_line_items, payload}} when is_list(lines) and lines != [] ->
        payload

      {_lines, {line_items, payload}} when is_list(line_items) ->
        Map.put(payload, "lines", line_items)

      {_lines, {_line_items, payload}} ->
        payload
    end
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

      MapSet.member?(@date_fields, key) ->
        normalize_date(value)

      true ->
        value
    end
  end

  defp normalize_value(_key, %DateTime{} = value), do: DateTime.to_iso8601(value)

  defp normalize_value(_key, %NaiveDateTime{} = value), do: NaiveDateTime.to_iso8601(value)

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

  defp normalize_date(%Date{} = value), do: Date.to_iso8601(value)

  defp normalize_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> Date.to_iso8601(date)
      {:error, _reason} -> value
    end
  end

  defp normalize_date(value), do: value

  defp decimal(nil), do: Decimal.new(0)

  defp decimal(value) do
    case Decimal.cast(value) do
      {:ok, decimal} -> decimal
      :error -> Decimal.new(0)
    end
  end

  defp string_keyed_subset?(map, allowed) do
    Enum.all?(Map.keys(map), &(is_binary(&1) and &1 in allowed))
  end
end
