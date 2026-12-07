# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.CreditMemo do
  @moduledoc """
  Versioned command, read-set, and write-set codec for canonical CreditMemos.

  The command retains the accepted persisted root and canonical-only posting
  fields. Lines are addressed by a stable `line_key`, promoting a provider
  `line_ref` when necessary. Position, display number, account code, application
  chronology, and content equality are never identity.
  """

  alias Backfill.Provenance.PayloadDiff

  alias Backfill.Provenance.{
    CanonicalContent,
    Digest,
    HookExecutionEvidence,
    InvoiceLineIdentity,
    OpeningBalanceOccurrence
  }

  @behaviour Backfill.Provenance.ResourceCodec

  @codec "finance.credit_memo"
  @authenticated_create_version 1
  @authenticated_update_version 2
  @authenticated_semantic_version 3
  @authenticated_tombstone_version 4
  @authenticated_application_version 5
  @authenticated_opening_balance_version 6
  @application_schema_version 1
  @semantic_actions [:submit, :approve, :reject, :void, :delete, :update_application_balance]
  @locator_fields ~w(id source_id source_system connection_id)

  @header_fields ~w(
    id source_id source_system connection_id subsidiary_id document_number status
    approval_status application_status submitted_at approved_at approved_by reason_code memo
    currency total_amount subtotal tax_amount discount_amount amount_applied amount_remaining
    document_date effective_date issued_at applied_at refunded_at customer_id customer_name
    customer invoice_id applied_document_currency billing_address shipping_address billing_state
    billing_country_code lines dimensions metadata
  )

  @line_fields ~w(
    line_number line_key line_ref line_type detail description amount currency quantity
    unit_amount sku product_id class_id location_id account_id account_code tax_code tax_amount
    taxable_amount tax_rate tax_status tax_exempt_reason discount_amount amount_includes_tax
    tax_details product invoice_line_ref reason_code return_quantity dimensions metadata
  )

  @decimal_fields MapSet.new(~w(
    total_amount subtotal tax_amount discount_amount amount_applied amount_remaining amount
    quantity unit_amount taxable_amount tax_rate return_quantity rate basis_amount
    discount_percent subtotal_amount
  ))
  @datetime_fields MapSet.new(~w(
    submitted_at approved_at issued_at applied_at refunded_at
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
      @authenticated_tombstone_version,
      @authenticated_application_version,
      @authenticated_opening_balance_version
    ]

  @impl true
  def replayable_versions, do: retained_versions()

  @impl true
  def authenticated_versions, do: retained_versions()

  @doc "Returns the CreditMemo semantic actions supported by this codec."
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

  def version(:update_application_balance, dependencies) when is_map(dependencies),
    do: @authenticated_application_version

  def version(action, dependencies)
      when action in [:submit, :approve, :reject] and is_map(dependencies),
      do: @authenticated_semantic_version

  def version(:destroy, dependencies) when is_map(dependencies) do
    raise ArgumentError, "credit_memo_physical_destroy_forbidden"
  end

  def version(_action, _dependencies) do
    raise ArgumentError, "credit_memo command requires authenticated dependencies"
  end

  @impl true
  def version(action, dependencies, nil), do: version(action, dependencies)

  def version(
        nil,
        dependencies,
        %{"kind" => "opening_balance_command", "schema_version" => 1}
      )
      when is_map(dependencies),
      do: @authenticated_opening_balance_version

  def version(_action, _dependencies, _source_evidence) do
    raise ArgumentError, "credit_memo command source evidence is not supported"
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
      raise ArgumentError, "credit_memo command requires source_system and source_id"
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
    source_evidence = Keyword.get(opts, :source_evidence)
    codec_version = version(semantic_action, dependencies, source_evidence)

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
      "application_projection" => dependencies["application_projection"],
      "dependency_digest" => dependencies["dependency_digest"]
    }

    command =
      if semantic_action,
        do: Map.put(command, "semantic_action", Atom.to_string(semantic_action)),
        else: command

    command =
      if source_evidence,
        do: Map.put(command, "source_evidence", source_evidence),
        else: command

    command = put_atomic_companion_evidence(command, payload, opts)

    case classify(command) do
      {:conflict_required, "credit_memo_dependency_verification_required"} -> command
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
             @authenticated_tombstone_version,
             @authenticated_application_version,
             @authenticated_opening_balance_version
           ] and is_map(input_payload) do
    candidate = Map.put(command, "input_payload", canonical_payload(input_payload))

    case classify(candidate) do
      {:conflict_required, "credit_memo_dependency_verification_required"} -> candidate
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
      {:replayable, _state} -> candidate
    end
  end

  def retry_command!(codec_version, _command, _input_payload) do
    raise ArgumentError, "credit_memo command codec version #{codec_version} is not retained"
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
          "application_projection" => application_projection,
          "dependency_digest" => dependency_digest
        } = command
      )
      when is_integer(codec_version) and is_binary(operation) and is_map(input_payload) and
             is_map(payload) and is_map(hook_execution) and is_map(entity_reads) and
             is_map(application_projection) and is_binary(dependency_digest) do
    with :ok <- validate_command_shape(command),
         :ok <- validate_payload(input_payload),
         :ok <- validate_payload(payload),
         :ok <- validate_base(base_replayability, base_line_identity),
         :ok <- validate_line_identity(Map.get(input_payload, "lines", [])),
         :ok <- validate_line_identity(Map.get(payload, "lines", [])),
         :ok <- validate_account_authority(input_payload),
         :ok <- validate_account_authority(payload),
         :ok <- validate_source_evidence(command),
         :ok <- validate_application_evidence(Map.get(command, "application_evidence")),
         :ok <- validate_source_link_evidence(command),
         :ok <- validate_dependencies(command) do
      {:conflict_required, "credit_memo_dependency_verification_required"}
    end
  end

  def classify(_command), do: {:unsupported, "credit_memo_command_schema_unsupported"}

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

      {@authenticated_opening_balance_version, "replace", nil, "create", "before_save"} ->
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

      {@authenticated_application_version, "replace", "update_application_balance", "update",
       "not_hook_capable"} ->
        :ok

      _other ->
        {:unsupported, "credit_memo_command_schema_unsupported"}
    end
  end

  defp validate_payload(payload) do
    lines = Map.get(payload, "lines", [])

    cond do
      not string_keyed_subset?(payload, @header_fields) ->
        {:unsupported, "credit_memo_header_schema_unsupported"}

      not is_list(lines) or not Enum.all?(lines, &is_map/1) ->
        {:unsupported, "credit_memo_lines_schema_unsupported"}

      not Enum.all?(lines, &string_keyed_subset?(&1, @line_fields)) ->
        {:unsupported, "credit_memo_line_schema_unsupported"}

      true ->
        :ok
    end
  end

  defp validate_account_authority(payload) do
    payload
    |> Map.get("lines", [])
    |> Enum.reduce_while(:ok, fn line, :ok ->
      account_id = Map.get(line, "account_id")
      account_code = Map.get(line, "account_code")

      cond do
        account_code not in [nil, ""] and account_id in [nil, ""] ->
          {:halt, {:conflict_required, "credit_memo_account_id_required"}}

        account_id not in [nil, ""] and Ecto.UUID.cast(account_id) == :error ->
          {:halt, {:conflict_required, "credit_memo_account_id_invalid"}}

        true ->
          {:cont, :ok}
      end
    end)
  end

  defp validate_dependencies(command) do
    dependencies = %{
      "application_projection" => command["application_projection"],
      "entity_reads" => command["entity_reads"],
      "hook_execution" => command["hook_execution"]
    }

    with true <- valid_hook_execution?(command["hook_execution"]),
         true <- valid_entity_reads?(command["entity_reads"]),
         true <- valid_application_projection?(command["application_projection"]),
         true <-
           command["dependency_digest"] ==
             Digest.component("credit-memo-dependencies", dependencies) do
      :ok
    else
      false -> {:unsupported, "credit_memo_dependency_evidence_invalid"}
    end
  end

  defp validate_application_evidence(nil), do: :ok

  defp validate_application_evidence(%{
         "digest" => digest,
         "kind" => "credit_memo_application",
         "schema_version" => @application_schema_version,
         "state" => state
       })
       when is_binary(digest) and is_map(state) do
    if digest == Digest.component("credit-memo-application-evidence", state),
      do: :ok,
      else: {:unsupported, "credit_memo_application_evidence_invalid"}
  end

  defp validate_application_evidence(_evidence),
    do: {:unsupported, "credit_memo_application_evidence_invalid"}

  defp validate_source_evidence(%{
         "codec_version" => @authenticated_opening_balance_version,
         "source_evidence" => source_evidence
       }) do
    if OpeningBalanceOccurrence.valid_source_evidence?(source_evidence) and
         get_in(source_evidence, ["state", "resource"]) == "credit_memo",
       do: :ok,
       else: {:unsupported, "opening_balance_source_evidence_invalid"}
  end

  defp validate_source_evidence(%{"source_evidence" => _source_evidence}),
    do: {:unsupported, "credit_memo_source_evidence_invalid"}

  defp validate_source_evidence(_command), do: :ok

  defp validate_source_link_evidence(%{"source_link_evidence" => evidence} = command)
       when is_map(evidence) do
    input_payload = command["input_payload"]
    payload = command["payload"]
    state = evidence["state"]

    with %{
           "group_kind" => group_kind,
           "invoice_id" => invoice_id,
           "target_locator" => target_locator,
           "tenant_id" => tenant_id
         } <- state,
         true <- group_kind in ~w(ui api mcp),
         true <- evidence["kind"] == "credit_memo_source_link_authority",
         true <- evidence["schema_version"] == 1,
         true <-
           evidence["digest"] == Digest.component("credit-memo-source-link-authority", state),
         true <- Ecto.UUID.cast(tenant_id) != :error,
         true <- Ecto.UUID.cast(invoice_id) != :error,
         true <- Map.get(input_payload, "invoice_id") == invoice_id,
         true <- Map.get(payload, "invoice_id") == invoice_id,
         true <- target_locator == target_locator!(input_payload),
         true <- target_locator == target_locator!(payload) do
      :ok
    else
      _invalid -> {:unsupported, "credit_memo_source_link_evidence_invalid"}
    end
  end

  defp validate_source_link_evidence(%{"source_link_evidence" => _invalid}),
    do: {:unsupported, "credit_memo_source_link_evidence_invalid"}

  defp validate_source_link_evidence(_command), do: :ok

  @doc """
  Derives reciprocal settlement evidence from server-owned authority and the
  effective post-hook CreditMemo payload.
  """
  @spec application_evidence(map(), map()) :: {:ok, map()} | {:error, atom()}
  def application_evidence(
        %{
          "digest" => authority_digest,
          "kind" => "credit_memo_application_authority",
          "schema_version" => @application_schema_version,
          "state" => authority_state
        },
        payload
      )
      when is_binary(authority_digest) and is_map(authority_state) and is_map(payload) do
    normalized = normalize_payload(payload)
    target_locator = target_locator!(normalized)

    with true <-
           authority_digest ==
             Digest.component("credit-memo-application-authority", authority_state),
         true <- authority_state["target_locator"] == target_locator do
      state =
        authority_state
        |> Map.put("amount_applied", Map.get(normalized, "amount_applied"))
        |> Map.put("amount_remaining", Map.get(normalized, "amount_remaining"))
        |> Map.put("application_status", Map.get(normalized, "application_status"))
        |> Map.put("customer_id", Map.get(normalized, "customer_id"))
        |> Map.put("credit_memo_amount", Map.get(normalized, "total_amount"))

      {:ok,
       %{
         "digest" => Digest.component("credit-memo-application-evidence", state),
         "kind" => "credit_memo_application",
         "schema_version" => @application_schema_version,
         "state" => state
       }}
    else
      false -> {:error, :credit_memo_application_authority_invalid}
    end
  end

  def application_evidence(_authority, _payload),
    do: {:error, :credit_memo_application_authority_invalid}

  defp put_atomic_companion_evidence(command, payload, opts) do
    case Keyword.get(opts, :atomic_companion_evidence) do
      %{"kind" => "credit_memo_application_authority"} = authority ->
        case application_evidence(authority, payload) do
          {:ok, evidence} ->
            Map.put(command, "application_evidence", evidence)

          {:error, reason} ->
            Map.put(command, "application_evidence", %{
              "invalid_authority" => Atom.to_string(reason)
            })
        end

      %{"kind" => "credit_memo_source_link_authority"} = evidence ->
        Map.put(command, "source_link_evidence", evidence)

      invalid when not is_nil(invalid) ->
        Map.put(command, "source_link_evidence", %{"invalid_authority" => inspect(invalid)})

      _none ->
        command
    end
  end

  defp valid_hook_execution?(evidence) do
    HookExecutionEvidence.valid_evidence?(evidence) and
      get_in(evidence, ["selection", "entity_type"]) == "CreditMemo" and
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

  defp valid_application_projection?(%{
         "amount_applied" => amount_applied,
         "amount_remaining" => amount_remaining,
         "application_status" => status,
         "edge_authority" => "not_claimed",
         "schema_version" => 1
       })
       when status in ~w(open partially_applied applied) do
    match?({:ok, _}, Decimal.cast(amount_applied)) and
      match?({:ok, _}, Decimal.cast(amount_remaining))
  end

  defp valid_application_projection?(_projection), do: false

  defp validate_base("unsupported", _identity),
    do: {:unsupported, "credit_memo_base_schema_unsupported"}

  defp validate_base("account_id_required", _identity),
    do: {:conflict_required, "credit_memo_base_account_id_required"}

  defp validate_base(_replayability, "missing"),
    do: {:conflict_required, "credit_memo_base_line_key_missing"}

  defp validate_base(_replayability, "unstable"),
    do: {:conflict_required, "credit_memo_base_line_key_unstable"}

  defp validate_base(_replayability, "duplicate"),
    do: {:conflict_required, "credit_memo_base_line_key_duplicate"}

  defp validate_base(_replayability, _identity), do: :ok

  defp validate_line_identity(lines) do
    keys = Enum.map(lines, &Map.get(&1, "line_key"))

    cond do
      Enum.any?(keys, &(&1 in [nil, ""])) ->
        {:conflict_required, "credit_memo_line_key_missing"}

      Enum.any?(keys, &InvoiceLineIdentity.unstable_ui_key?/1) ->
        {:conflict_required, "credit_memo_line_key_unstable"}

      length(keys) != MapSet.size(MapSet.new(keys)) ->
        {:conflict_required, "credit_memo_line_key_duplicate"}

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
        "application_projection" => application_projection,
        "dependency_digest" => dependency_digest
      } ->
        Map.merge(read_set, %{
          "hook_execution" => hook_execution,
          "entity_reads" => entity_reads,
          "application_projection" => application_projection,
          "dependency_digest" => dependency_digest
        })
        |> maybe_put_application_evidence(command)
        |> maybe_put_source_link_evidence(command)
        |> maybe_put_source_evidence(command)

      _command ->
        read_set
    end
  end

  defp maybe_put_application_evidence(read_set, %{"application_evidence" => evidence}),
    do: Map.put(read_set, "application_evidence", evidence)

  defp maybe_put_application_evidence(read_set, _command), do: read_set

  defp maybe_put_source_link_evidence(read_set, %{"source_link_evidence" => evidence}),
    do: Map.put(read_set, "source_link_evidence", evidence)

  defp maybe_put_source_link_evidence(read_set, _command), do: read_set

  defp maybe_put_source_evidence(read_set, %{"source_evidence" => source_evidence}),
    do: Map.put(read_set, "source_evidence", source_evidence)

  defp maybe_put_source_evidence(read_set, _command), do: read_set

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
