# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.Payment do
  @moduledoc """
  Versioned command, read-set, and write-set codec for canonical Payments.

  Payment allocations are addressed only by immutable `allocation_id`. Provider
  invoice labels and list position remain ordinary referenced content; neither
  is promoted to allocation identity. Account authority is always the UUID in
  `deposit_to_account_id` or an operational adjustment's `account_id`.
  """

  alias Backfill.Provenance.{CanonicalContent, Digest, HookExecutionEvidence}
  alias Backfill.Provenance.PayloadDiff

  @behaviour Backfill.Provenance.ResourceCodec

  @codec "finance.payment"
  @authenticated_create_version 1
  @authenticated_update_version 2
  @authenticated_semantic_version 3
  @authenticated_void_version 4
  @application_schema_version 1
  @semantic_actions [:complete, :void, :delete, :link_to_payout]
  @locator_fields ~w(id source_id source_system connection_id)

  @payment_fields ~w(
    id source_id source_system connection_id subsidiary_id amount currency status customer_id
    invoice_id payment_method payment_method_type payment_method_details reference_number memo
    deposit_to_account_id deposit_to_account_code fees balance_transaction_id fee_amount
    net_amount tax_amount fee_details settlement_payout_id source_currency settlement_currency
    exchange_rate occurred_at settled_at allocations dimensions source_metadata metadata
  )

  @allocation_fields ~w(
    allocation_id invoice_id amount allocated_at document_amount document_currency
    settlement_amount settlement_currency original_document_amount
    original_functional_carrying_amount previously_applied_document_amount
    previously_relieved_functional_amount historical_rate historical_rate_date
    historical_rate_source historical_rate_metadata operational_adjustments final_allocation
  )

  @adjustment_fields ~w(
    type account_id side transaction_amount transaction_currency functional_amount exchange_rate
    exchange_rate_date exchange_rate_source exchange_rate_metadata
  )

  @decimal_fields MapSet.new(~w(
    amount fees fee_amount net_amount tax_amount exchange_rate document_amount settlement_amount
    original_document_amount original_functional_carrying_amount
    previously_applied_document_amount previously_relieved_functional_amount historical_rate
    transaction_amount functional_amount
  ))

  @datetime_fields MapSet.new(~w(occurred_at settled_at allocated_at))
  @date_fields MapSet.new(~w(historical_rate_date exchange_rate_date))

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
      @authenticated_void_version
    ]

  @impl true
  def replayable_versions, do: retained_versions()

  @impl true
  def authenticated_versions, do: retained_versions()

  @doc "Returns the Payment semantic actions supported by this codec."
  @spec semantic_actions() :: [atom()]
  def semantic_actions, do: @semantic_actions

  @impl true
  def version(action, dependencies)

  def version(nil, %{"hook_execution" => %{"selection" => %{"action_type" => "create"}}}),
    do: @authenticated_create_version

  def version(nil, %{"hook_execution" => %{"selection" => %{"action_type" => "update"}}}),
    do: @authenticated_update_version

  def version(action, dependencies) when action in [:void, :delete] and is_map(dependencies),
    do: @authenticated_void_version

  def version(action, dependencies)
      when action in [:complete, :link_to_payout] and is_map(dependencies),
      do: @authenticated_semantic_version

  def version(:destroy, dependencies) when is_map(dependencies) do
    raise ArgumentError, "payment_physical_destroy_forbidden"
  end

  def version(_action, _dependencies) do
    raise ArgumentError, "payment command requires authenticated dependencies"
  end

  @impl true
  def version(action, dependencies, nil), do: version(action, dependencies)

  def version(_action, _dependencies, _source_evidence) do
    raise ArgumentError, "payment command source evidence is not supported"
  end

  @impl true
  def normalize_payload(payload) when is_map(payload) do
    payload
    |> normalize_string_map()
    |> normalize_deposit_account_alias()
    |> put_defaults()
    |> normalize_allocations()
    |> normalize_allocation_invoice_reference()
  end

  @impl true
  def target_locator!(payload) when is_map(payload) do
    source_system = Map.get(payload, "source_system")
    source_id = Map.get(payload, "source_id") || Map.get(payload, "id")

    if source_system in [nil, ""] or source_id in [nil, ""] do
      raise ArgumentError, "payment command requires source_system and source_id"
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

    command = put_application_evidence(command, payload, opts)

    case classify(command) do
      {:conflict_required, "payment_dependency_verification_required"} -> command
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
             @authenticated_void_version
           ] and is_map(input_payload) do
    candidate = Map.put(command, "input_payload", canonical_payload(input_payload))

    case classify(candidate) do
      {:conflict_required, "payment_dependency_verification_required"} -> candidate
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
      {:replayable, _state} -> candidate
    end
  end

  def retry_command!(codec_version, _stored_command, _input_payload) do
    raise ArgumentError, "payment command codec version #{codec_version} is not retained"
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
         :ok <- validate_allocation_identity(input_payload),
         :ok <- validate_allocation_identity(payload),
         :ok <- validate_allocation_invoice_reference(input_payload),
         :ok <- validate_allocation_invoice_reference(payload),
         :ok <- validate_account_authority(input_payload),
         :ok <- validate_account_authority(payload),
         :ok <- validate_application_evidence(Map.get(command, "application_evidence")),
         :ok <- validate_dependencies(command) do
      {:conflict_required, "payment_dependency_verification_required"}
    end
  end

  def classify(_command), do: {:unsupported, "payment_command_schema_unsupported"}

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

    header_changes =
      current
      |> Map.drop(["allocations" | @locator_fields])
      |> PayloadDiff.changed_paths(Map.drop(base, ["allocations" | @locator_fields]), "")

    %{
      "header" => header_changes,
      "allocations" =>
        allocation_changes(
          Map.get(current, "allocations", []),
          Map.get(base, "allocations", [])
        )
    }
  end

  defp command_operation(nil), do: "replace"
  defp command_operation(:complete), do: "patch"
  defp command_operation(action) when action in [:void, :delete], do: "tombstone"
  defp command_operation(:link_to_payout), do: "correct"

  defp validate_command_shape(command) do
    shape = {
      command["codec_version"],
      command["operation"],
      command["semantic_action"]
    }

    case shape do
      {@authenticated_create_version, "replace", nil} -> :ok
      {@authenticated_update_version, "replace", nil} -> :ok
      {@authenticated_semantic_version, "patch", "complete"} -> :ok
      {@authenticated_semantic_version, "correct", "link_to_payout"} -> :ok
      {@authenticated_void_version, "tombstone", "void"} -> :ok
      {@authenticated_void_version, "tombstone", "delete"} -> :ok
      _other -> {:unsupported, "payment_command_schema_unsupported"}
    end
  end

  defp validate_payload(payload) do
    allocations = Map.get(payload, "allocations", [])

    cond do
      not string_keyed_subset?(payload, @payment_fields) ->
        {:unsupported, "payment_header_schema_unsupported"}

      not is_list(allocations) or not Enum.all?(allocations, &is_map/1) ->
        {:unsupported, "payment_allocations_schema_unsupported"}

      not Enum.all?(allocations, &string_keyed_subset?(&1, @allocation_fields)) ->
        {:unsupported, "payment_allocation_schema_unsupported"}

      Enum.any?(allocations, fn allocation ->
        adjustments = Map.get(allocation, "operational_adjustments", [])

        not is_list(adjustments) or not Enum.all?(adjustments, &is_map/1) or
            not Enum.all?(adjustments, &string_keyed_subset?(&1, @adjustment_fields))
      end) ->
        {:unsupported, "payment_adjustment_schema_unsupported"}

      true ->
        :ok
    end
  end

  defp validate_base("replayable"), do: :ok
  defp validate_base("none"), do: :ok

  defp validate_base("allocation_identity_required"),
    do: {:conflict_required, "payment_base_allocation_identity_required"}

  defp validate_base("allocation_reference_conflict"),
    do: {:conflict_required, "payment_base_allocation_invoice_reference_conflict"}

  defp validate_base("account_id_required"),
    do: {:conflict_required, "payment_base_account_id_required"}

  defp validate_base(_other), do: {:unsupported, "payment_base_schema_unsupported"}

  defp validate_allocation_identity(payload) do
    allocations = Map.get(payload, "allocations", [])
    ids = Enum.map(allocations, &Map.get(&1, "allocation_id"))

    cond do
      Enum.any?(allocations, &(Map.get(&1, "invoice_id") in [nil, ""])) ->
        {:conflict_required, "payment_allocation_invoice_reference_required"}

      Enum.any?(ids, &(&1 in [nil, ""])) ->
        {:conflict_required, "payment_allocation_id_required"}

      length(ids) != MapSet.size(MapSet.new(ids)) ->
        {:conflict_required, "payment_allocation_id_duplicate"}

      true ->
        :ok
    end
  end

  defp validate_allocation_invoice_reference(payload) do
    header_invoice_id = Map.get(payload, "invoice_id")

    allocation_invoice_ids =
      payload
      |> Map.get("allocations", [])
      |> Enum.map(&Map.get(&1, "invoice_id"))
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()

    case {header_invoice_id, allocation_invoice_ids} do
      {header, [allocation_invoice_id]} when header == allocation_invoice_id ->
        :ok

      {header, _allocation_invoice_ids} when header in [nil, ""] ->
        :ok

      {_header, []} ->
        :ok

      {_header, _allocation_invoice_ids} ->
        {:conflict_required, "payment_allocation_invoice_reference_conflict"}
    end
  end

  defp validate_account_authority(payload) do
    deposit_id = Map.get(payload, "deposit_to_account_id")
    deposit_code = Map.get(payload, "deposit_to_account_code")

    adjustment_ids =
      payload
      |> Map.get("allocations", [])
      |> Enum.flat_map(&Map.get(&1, "operational_adjustments", []))
      |> Enum.map(&Map.get(&1, "account_id"))

    cond do
      deposit_code not in [nil, ""] and deposit_id in [nil, ""] ->
        {:conflict_required, "payment_deposit_account_id_required"}

      deposit_id not in [nil, ""] and Ecto.UUID.cast(deposit_id) == :error ->
        {:conflict_required, "payment_deposit_account_id_invalid"}

      Enum.any?(adjustment_ids, &(&1 in [nil, ""])) ->
        {:conflict_required, "payment_adjustment_account_id_required"}

      Enum.any?(adjustment_ids, &(Ecto.UUID.cast(&1) == :error)) ->
        {:conflict_required, "payment_adjustment_account_id_invalid"}

      true ->
        :ok
    end
  end

  defp validate_dependencies(%{
         "hook_execution" => hook_execution,
         "entity_reads" => entity_reads,
         "dependency_digest" => digest
       }) do
    expected =
      Digest.component("payment-dependencies", %{
        "entity_reads" => entity_reads,
        "hook_execution" => hook_execution
      })

    cond do
      not HookExecutionEvidence.valid_evidence?(hook_execution) ->
        {:unsupported, "payment_hook_execution_evidence_invalid"}

      not valid_entity_reads?(entity_reads) ->
        {:unsupported, "payment_entity_reads_invalid"}

      digest != expected ->
        {:unsupported, "payment_dependency_digest_invalid"}

      true ->
        :ok
    end
  end

  defp validate_application_evidence(nil), do: :ok

  defp validate_application_evidence(%{
         "digest" => digest,
         "kind" => "payment_application",
         "schema_version" => @application_schema_version,
         "state" => state
       })
       when is_binary(digest) and is_map(state) do
    if digest == Digest.component("payment-application-evidence", state),
      do: :ok,
      else: {:unsupported, "payment_application_evidence_invalid"}
  end

  defp validate_application_evidence(_evidence),
    do: {:unsupported, "payment_application_evidence_invalid"}

  @doc """
  Derives the reciprocal application evidence from server-owned authority and
  the effective, post-hook Payment payload.
  """
  @spec application_evidence(map(), map()) :: {:ok, map()} | {:error, atom()}
  def application_evidence(
        %{
          "digest" => authority_digest,
          "kind" => "bank_transaction_mutation_authority",
          "schema_version" => 1,
          "state" => %{"application_authority" => application_authority} = authority_state
        },
        payload
      )
      when is_binary(authority_digest) and is_map(application_authority) and is_map(payload) do
    if authority_digest ==
         Digest.component("bank-transaction-mutation-authority", authority_state) do
      application_evidence(application_authority, payload)
    else
      {:error, :payment_application_authority_invalid}
    end
  end

  def application_evidence(
        %{
          "digest" => authority_digest,
          "kind" => "payment_application_authority",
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
             Digest.component("payment-application-authority", authority_state),
         true <- authority_state["target_locator"] == target_locator do
      state =
        authority_state
        |> Map.put("allocations", Map.get(normalized, "allocations", []))
        |> Map.put("customer_id", Map.get(normalized, "customer_id"))
        |> Map.put("payment_amount", Map.get(normalized, "amount"))

      {:ok,
       %{
         "digest" => Digest.component("payment-application-evidence", state),
         "kind" => "payment_application",
         "schema_version" => @application_schema_version,
         "state" => state
       }}
    else
      false -> {:error, :payment_application_authority_invalid}
    end
  end

  def application_evidence(_authority, _payload),
    do: {:error, :payment_application_authority_invalid}

  defp put_application_evidence(command, payload, opts) do
    case Keyword.get(opts, :atomic_companion_evidence) do
      authority when is_map(authority) ->
        case application_evidence(authority, payload) do
          {:ok, evidence} ->
            Map.put(command, "application_evidence", evidence)

          {:error, reason} ->
            Map.put(command, "application_evidence", %{
              "invalid_authority" => Atom.to_string(reason)
            })
        end

      _none ->
        command
    end
  end

  defp valid_entity_reads?(%{
         "accounts" => accounts,
         "customer" => customer,
         "invoices" => invoices,
         "fx" => fx,
         "schema_version" => 1
       })
       when is_list(accounts) and is_list(invoices) and (is_map(customer) or is_nil(customer)) and
              (is_map(fx) or is_nil(fx)) do
    Enum.all?(accounts, &valid_entity_read?(&1, "account")) and
      Enum.all?(invoices, &valid_invoice_read?/1) and
      (is_nil(customer) or valid_entity_read?(customer, "customer"))
  end

  defp valid_entity_reads?(_reads), do: false

  defp valid_entity_read?(
         %{
           "entity" => entity,
           "id" => id,
           "source_id" => source_id,
           "source_system" => source_system,
           "tenant_id" => tenant_id
         },
         entity
       ) do
    Enum.all?([id, source_id, source_system, tenant_id], &is_binary/1) and
      Ecto.UUID.cast(id) != :error and Ecto.UUID.cast(tenant_id) != :error
  end

  defp valid_entity_read?(_read, _entity), do: false

  defp valid_invoice_read?(%{
         "content_hash" => content_hash,
         "document_type" => document_type,
         "entity" => "invoice",
         "id" => id,
         "source_id" => source_id,
         "source_system" => source_system,
         "tenant_id" => tenant_id,
         "version_id" => version_id
       }) do
    document_type in ["invoice", "finance.invoice"] and
      Enum.all?([content_hash, id, source_id, source_system, tenant_id, version_id], &is_binary/1) and
      Ecto.UUID.cast(id) != :error and Ecto.UUID.cast(tenant_id) != :error and
      Ecto.UUID.cast(version_id) != :error
  end

  defp valid_invoice_read?(_read), do: false

  defp put_dependencies(read_set, command) do
    read_set
    |> Map.put("hook_execution", Map.get(command, "hook_execution"))
    |> Map.put("entity_reads", Map.get(command, "entity_reads"))
    |> Map.put("dependency_digest", Map.get(command, "dependency_digest"))
    |> maybe_put_application_evidence(command)
  end

  defp maybe_put_application_evidence(read_set, %{"application_evidence" => evidence}),
    do: Map.put(read_set, "application_evidence", evidence)

  defp maybe_put_application_evidence(read_set, _command), do: read_set

  defp base_replayability(nil), do: "none"

  defp base_replayability(payload) when is_map(payload) do
    normalized = normalize_payload(payload)

    cond do
      validate_payload(normalized) != :ok ->
        "unsupported"

      validate_allocation_identity(normalized) != :ok ->
        "allocation_identity_required"

      validate_allocation_invoice_reference(normalized) != :ok ->
        "allocation_reference_conflict"

      validate_account_authority(normalized) != :ok ->
        "account_id_required"

      true ->
        "replayable"
    end
  end

  defp canonical_payload(payload) do
    payload
    |> normalize_payload()
    |> CanonicalContent.strip_server_origin()
  end

  defp normalize_deposit_account_alias(payload) do
    deposit_id =
      Map.get(payload, "deposit_to_account_id") || Map.get(payload, "deposit_account_id")

    payload
    |> Map.delete("deposit_account_id")
    |> Map.put("deposit_to_account_id", deposit_id)
  end

  defp put_defaults(payload) do
    payload
    |> Map.put_new("allocations", [])
    |> Map.put_new("dimensions", %{})
    |> Map.put_new("fee_details", [])
    |> Map.put_new("metadata", %{})
    |> Map.put_new("payment_method_details", %{})
    |> Map.put_new("source_metadata", %{})
  end

  defp normalize_allocations(payload) do
    allocations =
      payload
      |> Map.get("allocations", [])
      |> Enum.map(fn allocation ->
        allocation
        |> Map.put_new("historical_rate_metadata", %{})
        |> Map.put_new("operational_adjustments", [])
        |> Map.update!("operational_adjustments", fn adjustments ->
          Enum.sort_by(adjustments, &Digest.component("payment-adjustment-order", &1))
        end)
      end)
      |> Enum.sort_by(fn allocation ->
        {Map.get(allocation, "allocation_id", ""),
         Digest.component("payment-allocation-order", allocation)}
      end)

    Map.put(payload, "allocations", allocations)
  end

  defp normalize_allocation_invoice_reference(payload) do
    header_invoice_id = Map.get(payload, "invoice_id")

    invoice_ids =
      payload
      |> Map.get("allocations", [])
      |> Enum.map(&Map.get(&1, "invoice_id"))
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()

    case {header_invoice_id, invoice_ids} do
      {header, [invoice_id]} when header in [nil, ""] ->
        Map.put(payload, "invoice_id", invoice_id)

      {_header, _invoice_ids} ->
        payload
    end
  end

  defp normalize_string_map(map) when is_map(map) do
    Map.new(map, fn {key, value} ->
      key = to_string(key)
      {key, normalize_value(key, value)}
    end)
  end

  defp normalize_value(_key, %Decimal{} = value),
    do: value |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp normalize_value(_key, %DateTime{} = value), do: normalize_datetime(value)

  defp normalize_value(_key, %NaiveDateTime{} = value),
    do: value |> DateTime.from_naive!("Etc/UTC") |> normalize_datetime()

  defp normalize_value(_key, %Date{} = value), do: Date.to_iso8601(value)
  defp normalize_value(_key, %Time{} = value), do: Time.to_iso8601(value)

  defp normalize_value(_key, %{__struct__: _} = value),
    do: value |> Map.from_struct() |> normalize_string_map()

  defp normalize_value(_key, value) when is_map(value), do: normalize_string_map(value)

  defp normalize_value(_key, value) when is_list(value) do
    Enum.map(value, fn
      nested when is_map(nested) -> normalize_string_map(nested)
      nested -> normalize_value(nil, nested)
    end)
  end

  defp normalize_value(key, value) do
    cond do
      MapSet.member?(@decimal_fields, key) ->
        normalize_decimal(value)

      MapSet.member?(@datetime_fields, key) ->
        normalize_datetime(value)

      MapSet.member?(@date_fields, key) ->
        normalize_date(value)

      is_atom(value) and value not in [nil, true, false] ->
        Atom.to_string(value)

      true ->
        value
    end
  end

  defp normalize_decimal(nil), do: nil

  defp normalize_decimal(value) do
    case Decimal.cast(value) do
      {:ok, decimal} -> decimal |> Decimal.normalize() |> Decimal.to_string(:normal)
      :error -> value
    end
  end

  defp normalize_datetime(nil), do: nil

  defp normalize_datetime(%DateTime{} = value) do
    value
    |> DateTime.to_unix(:microsecond)
    |> DateTime.from_unix!(:microsecond)
    |> DateTime.to_iso8601()
  end

  defp normalize_datetime(%NaiveDateTime{} = value) do
    value
    |> DateTime.from_naive!("Etc/UTC")
    |> normalize_datetime()
  end

  defp normalize_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> normalize_datetime(datetime)
      {:error, _reason} -> value
    end
  end

  defp normalize_datetime(value), do: value

  defp normalize_date(nil), do: nil
  defp normalize_date(%Date{} = value), do: Date.to_iso8601(value)

  defp normalize_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> Date.to_iso8601(date)
      {:error, _reason} -> value
    end
  end

  defp normalize_date(value), do: value

  defp allocation_changes(current_allocations, base_allocations) do
    current = Map.new(current_allocations, &{Map.get(&1, "allocation_id"), &1})
    base = Map.new(base_allocations, &{Map.get(&1, "allocation_id"), &1})

    current
    |> Map.keys()
    |> Kernel.++(Map.keys(base))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(fn allocation_id ->
      allocation_change(
        allocation_id,
        Map.get(base, allocation_id),
        Map.get(current, allocation_id)
      )
    end)
  end

  defp allocation_change(allocation_id, nil, allocation) do
    [
      %{
        "allocation_id" => allocation_id,
        "operation" => "add",
        "paths" => allocation_paths(allocation)
      }
    ]
  end

  defp allocation_change(allocation_id, _base, nil) do
    [%{"allocation_id" => allocation_id, "operation" => "remove", "paths" => []}]
  end

  defp allocation_change(allocation_id, base, current) do
    paths =
      current
      |> Map.drop(["allocation_id"])
      |> PayloadDiff.changed_paths(
        Map.drop(base, ["allocation_id"]),
        "/allocations/#{escape_pointer(allocation_id)}"
      )

    if paths == [],
      do: [],
      else: [%{"allocation_id" => allocation_id, "operation" => "update", "paths" => paths}]
  end

  defp allocation_paths(allocation) do
    allocation
    |> Map.drop(["allocation_id"])
    |> Map.keys()
    |> Enum.sort()
    |> Enum.map(fn field ->
      %{
        "operation" => "set",
        "path" =>
          "/allocations/#{escape_pointer(Map.get(allocation, "allocation_id"))}/#{escape_pointer(field)}"
      }
    end)
  end

  defp string_keyed_subset?(map, allowed) do
    Enum.all?(Map.keys(map), &(is_binary(&1) and &1 in allowed))
  end

  defp escape_pointer(value) do
    value
    |> to_string()
    |> String.replace("~", "~0")
    |> String.replace("/", "~1")
  end
end
