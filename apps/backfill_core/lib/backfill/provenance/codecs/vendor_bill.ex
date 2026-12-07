# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.VendorBill do
  @moduledoc """
  Versioned command, read-set, and write-set codec for canonical VendorBills.

  The command retains the accepted persisted root and canonical-only posting
  fields. Lines are addressed by a stable `line_key`, promoting a provider
  `line_ref` when necessary. Position, display number, account code, payment
  chronology, and content equality are never identity.
  """

  alias Backfill.Provenance.PayloadDiff

  alias Backfill.Provenance.{
    CanonicalContent,
    Digest,
    HookExecutionEvidence,
    InvoiceLineIdentity,
    OpeningBalanceOccurrence,
    RecurringVendorBillOccurrence
  }

  @behaviour Backfill.Provenance.ResourceCodec

  @codec "finance.vendor_bill"
  @authenticated_create_version 1
  @authenticated_update_version 2
  @authenticated_semantic_version 3
  @authenticated_tombstone_version 4
  @authenticated_payment_version 5
  @authenticated_recurring_version 6
  @authenticated_opening_balance_version 7
  @payment_schema_version 1
  @semantic_actions [:submit, :approve, :reject, :void, :delete, :update_payment_balance]
  @locator_fields ~w(id source_id source_system connection_id)

  @header_fields ~w(
    id source_id source_system connection_id subsidiary_id document_number status
    approval_status payment_status submitted_at approved_at approved_by memo
    currency total_amount subtotal tax_amount discount_amount amount_paid amount_remaining
    document_date effective_date bill_date due_date paid_date vendor_id purchase_order_id
    is_1099_eligible form_1099_type billing_address shipping_address billing_state
    billing_country_code lines dimensions metadata
  )

  @line_fields ~w(
    line_number line_key line_ref line_type detail description amount currency quantity
    unit_amount sku product_id class_id location_id account_id account_code tax_code tax_amount
    taxable_amount tax_rate tax_status tax_exempt_reason discount_amount amount_includes_tax
    tax_details product billable customer_id dimensions metadata
  )

  @decimal_fields MapSet.new(~w(
    total_amount subtotal tax_amount discount_amount amount_paid amount_remaining amount
    quantity unit_amount taxable_amount tax_rate rate basis_amount discount_percent subtotal_amount
  ))
  @datetime_fields MapSet.new(~w(
    submitted_at approved_at
  ))
  @map_default_fields MapSet.new(~w(
    metadata dimensions product billing_address shipping_address detail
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
      @authenticated_payment_version,
      @authenticated_recurring_version,
      @authenticated_opening_balance_version
    ]

  @impl true
  def replayable_versions, do: retained_versions()

  @impl true
  def authenticated_versions, do: retained_versions()

  @doc "Returns the VendorBill semantic actions supported by this codec."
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

  def version(:update_payment_balance, dependencies) when is_map(dependencies),
    do: @authenticated_payment_version

  def version(action, dependencies)
      when action in [:submit, :approve, :reject] and is_map(dependencies),
      do: @authenticated_semantic_version

  def version(:destroy, dependencies) when is_map(dependencies) do
    raise ArgumentError, "vendor_bill_physical_destroy_forbidden"
  end

  def version(_action, _dependencies) do
    raise ArgumentError, "vendor_bill command requires authenticated dependencies"
  end

  @impl true
  def version(action, dependencies, nil), do: version(action, dependencies)

  def version(
        nil,
        dependencies,
        %{"kind" => "recurring_vendor_bill_template", "schema_version" => 1}
      )
      when is_map(dependencies),
      do: @authenticated_recurring_version

  def version(
        nil,
        dependencies,
        %{"kind" => "opening_balance_command", "schema_version" => 1}
      )
      when is_map(dependencies),
      do: @authenticated_opening_balance_version

  def version(_action, _dependencies, _source_evidence) do
    raise ArgumentError, "vendor_bill command source evidence is not supported"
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
      raise ArgumentError, "vendor_bill command requires source_system and source_id"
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
      "payment_projection" => dependencies["payment_projection"],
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
      {:conflict_required, "vendor_bill_dependency_verification_required"} -> command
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
             @authenticated_payment_version,
             @authenticated_recurring_version,
             @authenticated_opening_balance_version
           ] and is_map(input_payload) do
    candidate = Map.put(command, "input_payload", canonical_payload(input_payload))

    case classify(candidate) do
      {:conflict_required, "vendor_bill_dependency_verification_required"} -> candidate
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
      {:replayable, _state} -> candidate
    end
  end

  def retry_command!(codec_version, _command, _input_payload) do
    raise ArgumentError, "vendor_bill command codec version #{codec_version} is not retained"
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
          "payment_projection" => payment_projection,
          "dependency_digest" => dependency_digest
        } = command
      )
      when is_integer(codec_version) and is_binary(operation) and is_map(input_payload) and
             is_map(payload) and is_map(hook_execution) and is_map(entity_reads) and
             is_map(payment_projection) and is_binary(dependency_digest) do
    with :ok <- validate_command_shape(command),
         :ok <- validate_payload(input_payload),
         :ok <- validate_payload(payload),
         :ok <- validate_base(base_replayability, base_line_identity),
         :ok <- validate_line_identity(Map.get(input_payload, "lines", [])),
         :ok <- validate_line_identity(Map.get(payload, "lines", [])),
         :ok <- validate_account_authority(input_payload),
         :ok <- validate_account_authority(payload),
         :ok <- validate_source_evidence(command),
         :ok <- validate_payment_evidence(command),
         :ok <- validate_dependencies(command) do
      {:conflict_required, "vendor_bill_dependency_verification_required"}
    end
  end

  def classify(_command), do: {:unsupported, "vendor_bill_command_schema_unsupported"}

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

      {version, "replace", nil, "create", "before_save"}
      when version in [
             @authenticated_recurring_version,
             @authenticated_opening_balance_version
           ] ->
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

      {@authenticated_payment_version, "replace", "update_payment_balance", "update",
       "not_hook_capable"} ->
        :ok

      _other ->
        {:unsupported, "vendor_bill_command_schema_unsupported"}
    end
  end

  defp validate_payload(payload) do
    lines = Map.get(payload, "lines", [])

    cond do
      not string_keyed_subset?(payload, @header_fields) ->
        {:unsupported, "vendor_bill_header_schema_unsupported"}

      not is_list(lines) or not Enum.all?(lines, &is_map/1) ->
        {:unsupported, "vendor_bill_lines_schema_unsupported"}

      not Enum.all?(lines, &string_keyed_subset?(&1, @line_fields)) ->
        {:unsupported, "vendor_bill_line_schema_unsupported"}

      true ->
        :ok
    end
  end

  defp validate_account_authority(payload) do
    error =
      payload
      |> Map.get("lines", [])
      |> Enum.flat_map(fn line ->
        [
          {Map.get(line, "account_id"), Map.get(line, "account_code")},
          {get_in(line, ["detail", "account_id"]), get_in(line, ["detail", "account_code"])}
        ]
      end)
      |> Enum.find_value(&account_authority_error/1)

    error || :ok
  end

  defp account_authority_error({account_id, account_code})
       when account_code not in [nil, ""] and account_id in [nil, ""],
       do: {:conflict_required, "vendor_bill_account_id_required"}

  defp account_authority_error({account_id, _account_code})
       when account_id not in [nil, ""] do
    if Ecto.UUID.cast(account_id) == :error,
      do: {:conflict_required, "vendor_bill_account_id_invalid"}
  end

  defp account_authority_error(_reference), do: nil

  defp validate_dependencies(command) do
    dependencies = %{
      "payment_projection" => command["payment_projection"],
      "entity_reads" => command["entity_reads"],
      "hook_execution" => command["hook_execution"]
    }

    with true <- valid_hook_execution?(command["hook_execution"]),
         true <- valid_entity_reads?(command["entity_reads"]),
         true <- valid_payment_projection?(command["payment_projection"]),
         true <-
           command["dependency_digest"] ==
             Digest.component("vendor-bill-dependencies", dependencies) do
      :ok
    else
      false -> {:unsupported, "vendor_bill_dependency_evidence_invalid"}
    end
  end

  defp validate_payment_evidence(%{
         "semantic_action" => "update_payment_balance",
         "payment_evidence" => %{
           "digest" => digest,
           "kind" => "vendor_bill_payment",
           "schema_version" => @payment_schema_version,
           "state" => state
         }
       })
       when is_binary(digest) and is_map(state) do
    if digest == Digest.component("vendor-bill-payment-evidence", state),
      do: :ok,
      else: {:unsupported, "vendor_bill_payment_evidence_invalid"}
  end

  defp validate_payment_evidence(%{"semantic_action" => "update_payment_balance"}),
    do: {:unsupported, "vendor_bill_payment_evidence_required"}

  defp validate_payment_evidence(%{"payment_evidence" => _evidence}),
    do: {:unsupported, "vendor_bill_payment_evidence_invalid"}

  defp validate_payment_evidence(_command), do: :ok

  defp validate_source_evidence(%{
         "codec_version" => @authenticated_recurring_version,
         "source_evidence" => source_evidence
       }) do
    if RecurringVendorBillOccurrence.valid_source_evidence?(source_evidence),
      do: :ok,
      else: {:unsupported, "recurring_vendor_bill_source_evidence_invalid"}
  end

  defp validate_source_evidence(%{
         "codec_version" => @authenticated_opening_balance_version,
         "source_evidence" => source_evidence
       }) do
    if OpeningBalanceOccurrence.valid_source_evidence?(source_evidence) and
         get_in(source_evidence, ["state", "resource"]) == "vendor_bill",
       do: :ok,
       else: {:unsupported, "opening_balance_source_evidence_invalid"}
  end

  defp validate_source_evidence(%{"source_evidence" => _source_evidence}),
    do: {:unsupported, "vendor_bill_source_evidence_invalid"}

  defp validate_source_evidence(_command), do: :ok

  @doc """
  Derives reciprocal settlement evidence from server-owned authority and the
  effective post-hook VendorBill payload.
  """
  @spec payment_evidence(map(), map()) :: {:ok, map()} | {:error, atom()}
  def payment_evidence(
        %{
          "digest" => authority_digest,
          "kind" => "vendor_bill_payment_authority",
          "schema_version" => @payment_schema_version,
          "state" => authority_state
        },
        payload
      )
      when is_binary(authority_digest) and is_map(authority_state) and is_map(payload) do
    normalized = normalize_payload(payload)
    target_locator = target_locator!(normalized)

    with true <-
           authority_digest ==
             Digest.component("vendor-bill-payment-authority", authority_state),
         true <- authority_state["target_locator"] == target_locator do
      state =
        authority_state
        |> Map.put("amount_paid", Map.get(normalized, "amount_paid"))
        |> Map.put("amount_remaining", Map.get(normalized, "amount_remaining"))
        |> Map.put("payment_status", Map.get(normalized, "payment_status"))
        |> Map.put("vendor_id", Map.get(normalized, "vendor_id"))
        |> Map.put("vendor_bill_amount", Map.get(normalized, "total_amount"))

      {:ok,
       %{
         "digest" => Digest.component("vendor-bill-payment-evidence", state),
         "kind" => "vendor_bill_payment",
         "schema_version" => @payment_schema_version,
         "state" => state
       }}
    else
      false -> {:error, :vendor_bill_payment_authority_invalid}
    end
  end

  def payment_evidence(_authority, _payload),
    do: {:error, :vendor_bill_payment_authority_invalid}

  defp put_atomic_companion_evidence(command, payload, opts) do
    case Keyword.get(opts, :atomic_companion_evidence) do
      %{"kind" => "vendor_bill_payment_authority"} = authority ->
        case payment_evidence(authority, payload) do
          {:ok, evidence} ->
            Map.put(command, "payment_evidence", evidence)

          {:error, reason} ->
            Map.put(command, "payment_evidence", %{
              "invalid_authority" => Atom.to_string(reason)
            })
        end

      invalid when not is_nil(invalid) ->
        Map.put(command, "payment_evidence", %{"invalid_authority" => inspect(invalid)})

      _none ->
        command
    end
  end

  defp valid_hook_execution?(evidence) do
    HookExecutionEvidence.valid_evidence?(evidence) and
      get_in(evidence, ["selection", "entity_type"]) == "VendorBill" and
      get_in(evidence, ["selection", "event"]) == "before_save"
  end

  defp valid_entity_reads?(%{
         "accounts" => accounts,
         "vendor" => vendor,
         "schema_version" => 1
       })
       when is_list(accounts) and (is_map(vendor) or is_nil(vendor)) do
    Enum.all?(accounts, &valid_entity_read?(&1, "account")) and
      (is_nil(vendor) or valid_entity_read?(vendor, "vendor"))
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

  defp valid_payment_projection?(%{
         "amount_paid" => amount_paid,
         "amount_remaining" => amount_remaining,
         "payment_status" => status,
         "edge_authority" => "not_claimed",
         "schema_version" => 1
       })
       when status in ~w(unpaid partially_paid paid uncollectible) do
    match?({:ok, _}, Decimal.cast(amount_paid)) and
      match?({:ok, _}, Decimal.cast(amount_remaining))
  end

  defp valid_payment_projection?(_projection), do: false

  defp validate_base("unsupported", _identity),
    do: {:unsupported, "vendor_bill_base_schema_unsupported"}

  defp validate_base("account_id_required", _identity),
    do: {:conflict_required, "vendor_bill_base_account_id_required"}

  defp validate_base(_replayability, "missing"),
    do: {:conflict_required, "vendor_bill_base_line_key_missing"}

  defp validate_base(_replayability, "unstable"),
    do: {:conflict_required, "vendor_bill_base_line_key_unstable"}

  defp validate_base(_replayability, "duplicate"),
    do: {:conflict_required, "vendor_bill_base_line_key_duplicate"}

  defp validate_base(_replayability, _identity), do: :ok

  defp validate_line_identity(lines) do
    keys = Enum.map(lines, &Map.get(&1, "line_key"))

    cond do
      Enum.any?(keys, &(&1 in [nil, ""])) ->
        {:conflict_required, "vendor_bill_line_key_missing"}

      Enum.any?(keys, &InvoiceLineIdentity.unstable_ui_key?/1) ->
        {:conflict_required, "vendor_bill_line_key_unstable"}

      length(keys) != MapSet.size(MapSet.new(keys)) ->
        {:conflict_required, "vendor_bill_line_key_duplicate"}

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
        "payment_projection" => payment_projection,
        "dependency_digest" => dependency_digest
      } ->
        Map.merge(read_set, %{
          "hook_execution" => hook_execution,
          "entity_reads" => entity_reads,
          "payment_projection" => payment_projection,
          "dependency_digest" => dependency_digest
        })
        |> maybe_put_payment_evidence(command)
        |> maybe_put_source_evidence(command)

      _command ->
        read_set
    end
  end

  defp maybe_put_payment_evidence(read_set, %{"payment_evidence" => evidence}),
    do: Map.put(read_set, "payment_evidence", evidence)

  defp maybe_put_payment_evidence(read_set, _command), do: read_set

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
    |> Map.update("purchase_order_id", nil, &normalize_uuid_reference/1)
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

  defp normalize_value("metadata", value) when is_map(value) do
    normalized = normalize_string_map(value)

    case Map.get(value, "recurring_template_evidence") ||
           Map.get(value, :recurring_template_evidence) do
      nil -> normalized
      evidence -> Map.put(normalized, "recurring_template_evidence", evidence)
    end
  end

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
