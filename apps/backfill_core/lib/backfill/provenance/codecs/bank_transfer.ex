# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.BankTransfer do
  @moduledoc """
  Versioned command, read-set, and write-set codec for canonical BankTransfers.

  A transfer is one root occurrence. Its two account UUIDs, optional residual
  account UUID, exact money, transfer date, and accepted FX terms are bound in
  the command dependencies. Account codes are presentation fields only and can
  never substitute for UUID authority.
  """

  alias Backfill.Money.Currency
  alias Backfill.Provenance.{CanonicalContent, Digest, HookExecutionEvidence}

  @behaviour Backfill.Provenance.ResourceCodec

  @codec "finance.bank_transfer"
  @authenticated_create_version 1
  @authenticated_update_version 2
  @authenticated_approve_version 3
  @authenticated_tombstone_version 4
  @semantic_actions [:approve, :void, :delete]
  @locator_fields ~w(id source_id source_system connection_id)

  @transfer_fields ~w(
    id source_id source_system connection_id subsidiary_id transfer_number amount currency
    destination_amount destination_currency exchange_rate residual_account_id residual_type
    transfer_date memo from_account_id from_account_code to_account_id to_account_code status
    approved_at approved_by dimensions metadata
  )

  @decimal_fields MapSet.new(~w(amount destination_amount exchange_rate))
  @date_fields MapSet.new(~w(transfer_date))
  @datetime_fields MapSet.new(~w(approved_at))

  @impl true
  def id, do: @codec

  @impl true
  def content_hash_version, do: CanonicalContent.version()

  @impl true
  def retained_versions,
    do: [
      @authenticated_create_version,
      @authenticated_update_version,
      @authenticated_approve_version,
      @authenticated_tombstone_version
    ]

  @impl true
  def replayable_versions, do: retained_versions()

  @impl true
  def authenticated_versions, do: retained_versions()

  @doc "Returns the BankTransfer semantic actions supported by this codec."
  @spec semantic_actions() :: [atom()]
  def semantic_actions, do: @semantic_actions

  @impl true
  def version(action, dependencies)

  def version(nil, %{"hook_execution" => %{"selection" => %{"action_type" => "create"}}}),
    do: @authenticated_create_version

  def version(nil, %{"hook_execution" => %{"selection" => %{"action_type" => "update"}}}),
    do: @authenticated_update_version

  def version(:approve, dependencies) when is_map(dependencies),
    do: @authenticated_approve_version

  def version(action, dependencies) when action in [:void, :delete] and is_map(dependencies),
    do: @authenticated_tombstone_version

  def version(:destroy, dependencies) when is_map(dependencies) do
    raise ArgumentError, "bank_transfer_physical_destroy_forbidden"
  end

  def version(_action, _dependencies) do
    raise ArgumentError, "bank_transfer command requires authenticated dependencies"
  end

  @impl true
  def version(action, dependencies, nil), do: version(action, dependencies)

  def version(_action, _dependencies, _source_evidence) do
    raise ArgumentError, "bank_transfer command source evidence is not supported"
  end

  @impl true
  def normalize_payload(payload) when is_map(payload) do
    payload
    |> normalize_string_map()
    |> normalize_account_ids()
    |> normalize_currencies()
    |> put_defaults()
  end

  @impl true
  def target_locator!(payload) when is_map(payload) do
    payload = normalize_payload(payload)
    source_system = Map.get(payload, "source_system")
    source_id = Map.get(payload, "source_id")

    if source_system in [nil, ""] or source_id in [nil, ""] do
      raise ArgumentError, "bank_transfer command requires source_system and source_id"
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

    case classify(command) do
      {:conflict_required, "bank_transfer_dependency_verification_required"} -> command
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
             @authenticated_approve_version,
             @authenticated_tombstone_version
           ] and is_map(input_payload) do
    candidate = Map.put(command, "input_payload", canonical_payload(input_payload))

    case classify(candidate) do
      {:conflict_required, "bank_transfer_dependency_verification_required"} -> candidate
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
      {:replayable, _state} -> candidate
    end
  end

  def retry_command!(codec_version, _stored_command, _input_payload) do
    raise ArgumentError, "bank_transfer command codec version #{codec_version} is not retained"
  end

  @impl true
  def classify(
        %{
          "codec" => @codec,
          "codec_version" => codec_version,
          "operation" => operation,
          "base_replayability" => base_replayability,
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
         :ok <- validate_base(base_replayability),
         :ok <- validate_dependencies(payload, hook_execution, entity_reads, dependency_digest) do
      {:conflict_required, "bank_transfer_dependency_verification_required"}
    end
  end

  def classify(_command), do: {:unsupported, "bank_transfer_command_schema_unsupported"}

  @impl true
  def read_set(target_locator, head, command \\ %{})

  def read_set(target_locator, nil, command) do
    %{
      "document_head" => nil,
      "target_locator" => target_locator
    }
    |> put_dependencies(command)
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
    |> put_dependencies(command)
  end

  @impl true
  def write_set(%{"payload" => payload}, base_payload \\ nil) when is_map(payload) do
    current = normalize_payload(payload)
    base = normalize_payload(base_payload || %{})

    %{
      "header" =>
        current
        |> Map.drop(@locator_fields)
        |> changed_paths(Map.drop(base, @locator_fields), "")
    }
  end

  @doc "Returns the exact accepted-input FX evidence for a normalized transfer payload."
  @spec fx_evidence(map()) :: map()
  def fx_evidence(payload) when is_map(payload) do
    payload = normalize_payload(payload)
    source_currency = Map.get(payload, "currency")
    destination_currency = Map.get(payload, "destination_currency")

    %{
      "authority" => "accepted_input",
      "destination_amount" => Map.get(payload, "destination_amount"),
      "destination_currency" => destination_currency,
      "exchange_rate" => Map.get(payload, "exchange_rate"),
      "mode" =>
        if(source_currency == destination_currency, do: "same_currency", else: "cross_currency"),
      "source_amount" => Map.get(payload, "amount"),
      "source_currency" => source_currency,
      "transfer_date" => Map.get(payload, "transfer_date")
    }
  end

  defp command_operation(nil), do: "replace"
  defp command_operation(:approve), do: "patch"
  defp command_operation(action) when action in [:void, :delete], do: "tombstone"

  defp validate_command_shape(command) do
    case {command["codec_version"], command["operation"], command["semantic_action"]} do
      {@authenticated_create_version, "replace", nil} -> :ok
      {@authenticated_update_version, "replace", nil} -> :ok
      {@authenticated_approve_version, "patch", "approve"} -> :ok
      {@authenticated_tombstone_version, "tombstone", "void"} -> :ok
      {@authenticated_tombstone_version, "tombstone", "delete"} -> :ok
      _other -> {:unsupported, "bank_transfer_command_schema_unsupported"}
    end
  end

  defp validate_payload(payload) do
    with :ok <- validate_payload_shape(payload),
         :ok <- validate_locator(payload),
         :ok <- validate_account_authority(payload),
         :ok <- validate_money(payload),
         :ok <- validate_transfer_date(payload),
         do: validate_status(payload)
  end

  defp validate_payload_shape(payload) do
    if string_keyed_subset?(payload, @transfer_fields),
      do: :ok,
      else: {:unsupported, "bank_transfer_header_schema_unsupported"}
  end

  defp validate_locator(payload) do
    if Map.get(payload, "source_system") in [nil, ""] or
         Map.get(payload, "source_id") in [nil, ""] do
      {:conflict_required, "bank_transfer_locator_required"}
    else
      :ok
    end
  end

  defp validate_account_authority(payload) do
    from_id = Map.get(payload, "from_account_id")
    to_id = Map.get(payload, "to_account_id")
    residual_id = Map.get(payload, "residual_account_id")

    with :ok <- validate_required_account_ids(payload, from_id, to_id),
         :ok <- validate_account_id_formats(from_id, to_id, residual_id),
         do: validate_distinct_account_ids(from_id, to_id, residual_id)
  end

  defp validate_required_account_ids(payload, from_id, to_id) do
    cond do
      Map.get(payload, "from_account_code") not in [nil, ""] and from_id in [nil, ""] ->
        {:conflict_required, "bank_transfer_from_account_id_required"}

      Map.get(payload, "to_account_code") not in [nil, ""] and to_id in [nil, ""] ->
        {:conflict_required, "bank_transfer_to_account_id_required"}

      from_id in [nil, ""] ->
        {:conflict_required, "bank_transfer_from_account_id_required"}

      to_id in [nil, ""] ->
        {:conflict_required, "bank_transfer_to_account_id_required"}

      true ->
        :ok
    end
  end

  defp validate_account_id_formats(from_id, to_id, residual_id) do
    cond do
      Ecto.UUID.cast(from_id) == :error ->
        {:conflict_required, "bank_transfer_from_account_id_invalid"}

      Ecto.UUID.cast(to_id) == :error ->
        {:conflict_required, "bank_transfer_to_account_id_invalid"}

      residual_id not in [nil, ""] and Ecto.UUID.cast(residual_id) == :error ->
        {:conflict_required, "bank_transfer_residual_account_id_invalid"}

      true ->
        :ok
    end
  end

  defp validate_distinct_account_ids(from_id, to_id, residual_id) do
    cond do
      from_id == to_id ->
        {:conflict_required, "bank_transfer_accounts_must_be_distinct"}

      residual_id in [from_id, to_id] ->
        {:conflict_required, "bank_transfer_residual_account_must_be_distinct"}

      true ->
        :ok
    end
  end

  defp validate_money(payload) do
    source_currency = Map.get(payload, "currency")
    destination_currency = Map.get(payload, "destination_currency")

    with :ok <- positive_decimal(Map.get(payload, "amount"), "bank_transfer_amount_invalid"),
         :ok <- valid_currency(source_currency, "bank_transfer_currency_invalid"),
         :ok <- valid_currency(destination_currency, "bank_transfer_destination_currency_invalid") do
      if source_currency == destination_currency,
        do: validate_same_currency(payload),
        else: validate_cross_currency(payload)
    end
  end

  defp validate_same_currency(payload) do
    amount = decimal(Map.get(payload, "amount"))
    destination_amount = decimal(Map.get(payload, "destination_amount"))
    exchange_rate = decimal(Map.get(payload, "exchange_rate"))

    cond do
      is_nil(destination_amount) or not Decimal.equal?(amount, destination_amount) ->
        {:conflict_required, "bank_transfer_same_currency_amount_mismatch"}

      is_nil(exchange_rate) or not Decimal.equal?(exchange_rate, 1) ->
        {:conflict_required, "bank_transfer_same_currency_exchange_rate_invalid"}

      Map.get(payload, "residual_account_id") not in [nil, ""] or
          Map.get(payload, "residual_type") not in [nil, ""] ->
        {:conflict_required, "bank_transfer_same_currency_residual_forbidden"}

      true ->
        :ok
    end
  end

  defp validate_cross_currency(payload) do
    with :ok <-
           positive_decimal(
             Map.get(payload, "destination_amount"),
             "bank_transfer_destination_amount_invalid"
           ),
         :ok <-
           positive_decimal(
             Map.get(payload, "exchange_rate"),
             "bank_transfer_exchange_rate_invalid"
           ) do
      cond do
        Map.get(payload, "residual_account_id") in [nil, ""] ->
          {:conflict_required, "bank_transfer_residual_account_id_required"}

        Map.get(payload, "residual_type") not in ["fx", "fee"] ->
          {:conflict_required, "bank_transfer_residual_type_invalid"}

        true ->
          :ok
      end
    end
  end

  defp positive_decimal(value, reason) do
    case Decimal.cast(value) do
      {:ok, decimal} ->
        if not Decimal.nan?(decimal) and not Decimal.inf?(decimal) and
             Decimal.compare(decimal, 0) == :gt,
           do: :ok,
           else: {:conflict_required, reason}

      :error ->
        {:conflict_required, reason}
    end
  end

  defp valid_currency(value, reason) do
    case Currency.normalize_code(value) do
      {:ok, ^value} -> :ok
      _invalid -> {:conflict_required, reason}
    end
  end

  defp validate_transfer_date(%{"transfer_date" => value}) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, _date} -> :ok
      {:error, _reason} -> {:conflict_required, "bank_transfer_transfer_date_invalid"}
    end
  end

  defp validate_transfer_date(_payload),
    do: {:conflict_required, "bank_transfer_transfer_date_required"}

  defp validate_status(%{"status" => status}) when status in ~w(draft approved void), do: :ok
  defp validate_status(_payload), do: {:conflict_required, "bank_transfer_status_invalid"}

  defp validate_base("none"), do: :ok
  defp validate_base("replayable"), do: :ok

  defp validate_base("account_authority_required"),
    do: {:conflict_required, "bank_transfer_base_account_authority_required"}

  defp validate_base("financial_authority_required"),
    do: {:conflict_required, "bank_transfer_base_financial_authority_required"}

  defp validate_base(_other), do: {:unsupported, "bank_transfer_base_schema_unsupported"}

  defp validate_dependencies(payload, hook_execution, entity_reads, digest) do
    expected =
      Digest.component("bank-transfer-dependencies", %{
        "entity_reads" => entity_reads,
        "hook_execution" => hook_execution
      })

    cond do
      not HookExecutionEvidence.valid_evidence?(hook_execution) ->
        {:unsupported, "bank_transfer_hook_execution_evidence_invalid"}

      not valid_entity_reads?(entity_reads) ->
        {:unsupported, "bank_transfer_entity_reads_invalid"}

      not dependencies_match_payload?(payload, entity_reads) ->
        {:unsupported, "bank_transfer_dependency_authority_mismatch"}

      digest != expected ->
        {:unsupported, "bank_transfer_dependency_digest_invalid"}

      true ->
        :ok
    end
  end

  defp valid_entity_reads?(%{
         "from_account" => from_account,
         "to_account" => to_account,
         "residual_account" => residual_account,
         "fx" => fx,
         "schema_version" => 1
       })
       when is_map(from_account) and is_map(to_account) and
              (is_map(residual_account) or is_nil(residual_account)) and is_map(fx) do
    reads = Enum.reject([from_account, to_account, residual_account], &is_nil/1)
    tenant_ids = reads |> Enum.map(& &1["tenant_id"]) |> Enum.uniq()

    Enum.all?(reads, &valid_account_read?/1) and length(tenant_ids) == 1 and
      valid_fx_evidence?(fx)
  end

  defp valid_entity_reads?(_reads), do: false

  defp valid_account_read?(%{
         "entity" => "account",
         "id" => id,
         "source_id" => source_id,
         "source_system" => source_system,
         "tenant_id" => tenant_id
       }) do
    Enum.all?([id, source_id, source_system, tenant_id], &is_binary/1) and
      Ecto.UUID.cast(id) != :error and Ecto.UUID.cast(tenant_id) != :error
  end

  defp valid_account_read?(_read), do: false

  defp valid_fx_evidence?(%{
         "authority" => "accepted_input",
         "destination_amount" => destination_amount,
         "destination_currency" => destination_currency,
         "exchange_rate" => exchange_rate,
         "mode" => mode,
         "source_amount" => source_amount,
         "source_currency" => source_currency,
         "transfer_date" => transfer_date
       })
       when mode in ["same_currency", "cross_currency"] do
    Enum.all?(
      [
        destination_amount,
        destination_currency,
        exchange_rate,
        source_amount,
        source_currency,
        transfer_date
      ],
      &is_binary/1
    )
  end

  defp valid_fx_evidence?(_fx), do: false

  defp dependencies_match_payload?(payload, entity_reads) do
    from_account = entity_reads["from_account"]
    to_account = entity_reads["to_account"]
    residual_account = entity_reads["residual_account"]

    from_account["id"] == Map.get(payload, "from_account_id") and
      to_account["id"] == Map.get(payload, "to_account_id") and
      account_id(residual_account) == Map.get(payload, "residual_account_id") and
      entity_reads["fx"] == fx_evidence(payload)
  end

  defp account_id(nil), do: nil
  defp account_id(read), do: read["id"]

  defp put_dependencies(read_set, command) do
    read_set
    |> Map.put("hook_execution", Map.get(command, "hook_execution"))
    |> Map.put("entity_reads", Map.get(command, "entity_reads"))
    |> Map.put("dependency_digest", Map.get(command, "dependency_digest"))
  end

  defp base_replayability(nil), do: "none"

  defp base_replayability(payload) when is_map(payload) do
    normalized = normalize_payload(payload)

    cond do
      validate_payload_shape(normalized) != :ok -> "unsupported"
      validate_locator(normalized) != :ok -> "unsupported"
      validate_account_authority(normalized) != :ok -> "account_authority_required"
      validate_money(normalized) != :ok -> "financial_authority_required"
      validate_transfer_date(normalized) != :ok -> "unsupported"
      validate_status(normalized) != :ok -> "unsupported"
      true -> "replayable"
    end
  end

  defp canonical_payload(payload) do
    payload
    |> normalize_payload()
    |> CanonicalContent.strip_server_origin()
  end

  defp normalize_account_ids(payload) do
    Enum.reduce(~w(from_account_id to_account_id residual_account_id), payload, fn field, acc ->
      Map.update(acc, field, nil, &normalize_uuid/1)
    end)
  end

  defp normalize_uuid(nil), do: nil
  defp normalize_uuid(""), do: nil

  defp normalize_uuid(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> value
    end
  end

  defp normalize_currencies(payload) do
    payload
    |> Map.update("currency", nil, &normalize_currency/1)
    |> Map.update("destination_currency", nil, &normalize_currency/1)
  end

  defp normalize_currency(nil), do: nil

  defp normalize_currency(value) when is_binary(value) do
    case Currency.normalize_code(value) do
      {:ok, code} -> code
      {:error, _reason} -> value
    end
  end

  defp normalize_currency(value), do: value

  defp put_defaults(payload) do
    source_currency = Map.get(payload, "currency")
    destination_currency = Map.get(payload, "destination_currency") || source_currency
    same_currency? = source_currency == destination_currency

    payload
    |> Map.put("destination_currency", destination_currency)
    |> Map.update(
      "destination_amount",
      if(same_currency?, do: Map.get(payload, "amount")),
      fn
        nil when same_currency? -> Map.get(payload, "amount")
        value -> value
      end
    )
    |> Map.update("exchange_rate", if(same_currency?, do: "1"), fn
      nil when same_currency? -> "1"
      value -> value
    end)
    |> Map.put_new("dimensions", %{})
    |> Map.put_new("metadata", %{})
    |> Map.put_new("status", "draft")
  end

  defp normalize_string_map(map) when is_map(map) do
    Map.new(map, fn {key, value} ->
      key = to_string(key)
      {key, normalize_value(key, value)}
    end)
  end

  defp normalize_value(_key, %Decimal{} = value),
    do: value |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp normalize_value(_key, %Date{} = value), do: Date.to_iso8601(value)

  defp normalize_value(_key, %DateTime{} = value), do: normalize_datetime(value)

  defp normalize_value(_key, %NaiveDateTime{} = value),
    do: value |> DateTime.from_naive!("Etc/UTC") |> normalize_datetime()

  defp normalize_value(_key, %{__struct__: _} = value),
    do: value |> Map.from_struct() |> normalize_string_map()

  defp normalize_value(_key, value) when is_map(value), do: normalize_string_map(value)

  defp normalize_value(key, value) do
    cond do
      MapSet.member?(@decimal_fields, key) -> normalize_decimal(value)
      MapSet.member?(@date_fields, key) -> normalize_date(value)
      MapSet.member?(@datetime_fields, key) -> normalize_datetime(value)
      is_atom(value) and value not in [nil, true, false] -> Atom.to_string(value)
      true -> value
    end
  end

  defp normalize_decimal(nil), do: nil

  defp normalize_decimal(value) do
    case Decimal.cast(value) do
      {:ok, decimal} -> decimal |> Decimal.normalize() |> Decimal.to_string(:normal)
      :error -> value
    end
  end

  defp normalize_date(nil), do: nil
  defp normalize_date(%Date{} = value), do: Date.to_iso8601(value)

  defp normalize_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> Date.to_iso8601(date)
      {:error, _reason} -> value
    end
  end

  defp normalize_date(value), do: value

  defp normalize_datetime(nil), do: nil

  defp normalize_datetime(%DateTime{} = value) do
    value
    |> DateTime.to_unix(:microsecond)
    |> DateTime.from_unix!(:microsecond)
    |> DateTime.to_iso8601()
  end

  defp normalize_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> normalize_datetime(datetime)
      {:error, _reason} -> value
    end
  end

  defp normalize_datetime(value), do: value

  defp decimal(value) do
    case Decimal.cast(value) do
      {:ok, decimal} -> decimal
      :error -> nil
    end
  end

  defp string_keyed_subset?(map, allowed) when is_map(map) do
    Enum.all?(Map.keys(map), &(is_binary(&1) and &1 in allowed))
  end

  defp changed_paths(current, base, prefix) do
    current
    |> Map.keys()
    |> Kernel.++(Map.keys(base))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(fn key ->
      current_value = Map.get(current, key, :__missing__)
      base_value = Map.get(base, key, :__missing__)

      if current_value == base_value do
        []
      else
        [%{"operation" => "set", "path" => "#{prefix}/#{escape_pointer(key)}"}]
      end
    end)
  end

  defp escape_pointer(value) do
    value
    |> to_string()
    |> String.replace("~", "~0")
    |> String.replace("/", "~1")
  end
end
