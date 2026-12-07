# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.OpeningBalanceOccurrence do
  @moduledoc """
  Authenticated system occurrence for one customer or vendor opening balance.

  The persisted customer/vendor creation identity is the source command. A
  deterministic resource occurrence binds that command to one as-of date, one
  authoritative opening-balance-equity account UUID, and one registered resource
  writer. The entity and account are re-authenticated under row locks inside the
  shared writer transaction.
  """

  import Ecto.Query

  alias Backfill.Provenance.{
    Digest,
    GlMutationRegistry,
    MutationContext,
    MutationEventContext,
    ResourceAtomicCompanion,
    ResourcePropagation
  }

  alias Backfill.Repo

  alias Backfill.Resources.CanonicalMutation

  alias Backfill.Resources.Finance.{
    Account,
    Customer,
    Vendor
  }

  alias Backfill.TenantContext

  @behaviour ResourceAtomicCompanion

  @evidence_schema_version 1
  @executor_id "opening-balance-command"
  @executor_version "opening-balance-v1"
  @source_system "opening_balance"
  @stable_line_id "opening-balance-equity"
  @evidence_keys ~w(digest digest_codec_version kind schema_version state)
  @state_keys ~w(
    amount as_of_date currency entity opening_balance_account resource source_command
    source_locator stable_line_id tenant_id
  )

  @resource_entities %{
    invoice: :customer,
    credit_memo: :customer,
    vendor_bill: :vendor,
    vendor_credit: :vendor
  }

  @enforce_keys [
    :tenant_id,
    :entity_type,
    :entity_id,
    :resource,
    :amount,
    :currency,
    :as_of_date,
    :account_id,
    :source_evidence
  ]
  defstruct @enforce_keys

  @type entity_type :: :customer | :vendor
  @type resource :: :invoice | :credit_memo | :vendor_bill | :vendor_credit

  @type t :: %__MODULE__{
          tenant_id: Ecto.UUID.t(),
          entity_type: entity_type(),
          entity_id: Ecto.UUID.t(),
          resource: resource(),
          amount: Decimal.t(),
          currency: String.t(),
          as_of_date: Date.t(),
          account_id: Ecto.UUID.t(),
          source_evidence: map()
        }

  @doc "Builds one immutable opening-balance command for a registered resource writer."
  @spec prepare(
          Ecto.UUID.t(),
          entity_type(),
          Ecto.UUID.t(),
          resource(),
          Decimal.t() | String.t(),
          Date.t(),
          String.t()
        ) ::
          {:ok,
           %{
             atomic_companion: t(),
             mutation_context: MutationContext.t(),
             mutation_event: MutationEventContext.t(),
             payload: map(),
             source_evidence: map()
           }}
          | {:error, term()}
  def prepare(tenant_id, entity_type, entity_id, resource, amount, as_of_date, currency)
      when entity_type in [:customer, :vendor] and
             resource in [
               :invoice,
               :credit_memo,
               :vendor_bill,
               :vendor_credit
             ] do
    with {:ok, tenant_id} <- cast_uuid(tenant_id, :opening_balance_tenant_invalid),
         {:ok, entity_id} <- cast_uuid(entity_id, :opening_balance_entity_invalid),
         true <- Map.fetch!(@resource_entities, resource) == entity_type,
         {:ok, amount} <- positive_decimal(amount),
         {:ok, as_of_date} <- valid_date(as_of_date),
         {:ok, currency} <- valid_currency(currency),
         {:ok, entity, account} <- read_authority(tenant_id, entity_type, entity_id),
         state <-
           evidence_state(
             tenant_id,
             entity_type,
             entity,
             resource,
             amount,
             as_of_date,
             currency,
             account
           ),
         source_evidence <- build_source_evidence(state),
         :ok <- authenticate_existing_target(tenant_id, resource, state, source_evidence),
         context <- mutation_context(state),
         payload <- occurrence_payload(state),
         {:ok, event} <-
           ResourcePropagation.event_context(
             resource,
             context,
             payload,
             event_key(state)
           ) do
      {:ok,
       %{
         atomic_companion: %__MODULE__{
           tenant_id: tenant_id,
           entity_type: entity_type,
           entity_id: entity_id,
           resource: resource,
           amount: amount,
           currency: currency,
           as_of_date: as_of_date,
           account_id: account.id,
           source_evidence: source_evidence
         },
         mutation_context: context,
         mutation_event: event,
         payload: payload,
         source_evidence: source_evidence
       }}
    else
      false -> {:error, :opening_balance_resource_entity_mismatch}
      {:error, _reason} = error -> error
    end
  rescue
    Ecto.MultipleResultsError ->
      {:error, :opening_balance_authority_ambiguous}

    error in ArgumentError ->
      {:error, {:opening_balance_command_invalid, Exception.message(error)}}
  end

  def prepare(_tenant_id, _entity_type, _entity_id, _resource, _amount, _as_of_date, _currency),
    do: {:error, :opening_balance_command_invalid}

  @doc "Returns whether source evidence is an intact v1 opening-balance command."
  @spec valid_source_evidence?(term()) :: boolean()
  def valid_source_evidence?(
        %{
          "digest" => digest,
          "digest_codec_version" => 1,
          "kind" => "opening_balance_command",
          "schema_version" => @evidence_schema_version,
          "state" => state
        } = evidence
      )
      when is_binary(digest) and is_map(state) do
    with true <- Enum.sort(Map.keys(evidence)) == @evidence_keys,
         true <- Enum.sort(Map.keys(state)) == @state_keys,
         opening_account when is_map(opening_account) <- state["opening_balance_account"],
         true <-
           Enum.sort(Map.keys(opening_account)) ==
             ~w(account_id active slot tenant_id type),
         %{
           "account_id" => account_id,
           "active" => true,
           "slot" => "opening_balance_equity",
           "tenant_id" => account_tenant_id,
           "type" => account_type
         } <- opening_account,
         entity when is_map(entity) <- state["entity"],
         true <-
           Enum.sort(Map.keys(entity)) ==
             ~w(entity_id entity_type inserted_at source_id source_system tenant_id),
         %{
           "entity_id" => entity_id,
           "entity_type" => entity_type,
           "inserted_at" => inserted_at,
           "source_id" => source_id,
           "source_system" => source_system,
           "tenant_id" => entity_tenant_id
         } <- entity,
         source_command when is_map(source_command) <- state["source_command"],
         true <-
           Enum.sort(Map.keys(source_command)) ==
             ~w(command_id command_type schema_version),
         %{
           "command_id" => command_id,
           "command_type" => command_type,
           "schema_version" => 1
         } <- source_command,
         source_locator when is_map(source_locator) <- state["source_locator"],
         true <- Enum.sort(Map.keys(source_locator)) == ~w(source_id source_system),
         %{
           "source_id" => locator_source_id,
           "source_system" => @source_system
         } <- source_locator,
         true <- entity_type in ["customer", "vendor"],
         true <- command_type == "#{entity_type}_create",
         true <- state["resource"] in ~w(invoice credit_memo vendor_bill vendor_credit),
         true <- resource_entity(state["resource"]) == entity_type,
         true <- state["stable_line_id"] == @stable_line_id,
         true <- state["tenant_id"] == account_tenant_id,
         true <- state["tenant_id"] == entity_tenant_id,
         true <- uuid?(entity_tenant_id) and uuid?(entity_id) and uuid?(account_id),
         true <- is_binary(source_system) and source_system != "",
         true <- is_binary(source_id) and source_id != "",
         true <- account_type == "equity",
         true <- valid_datetime_string?(inserted_at),
         true <- valid_decimal_string?(state["amount"]),
         true <- valid_date_string?(state["as_of_date"]),
         true <- valid_currency_string?(state["currency"]),
         true <-
           command_id ==
             source_command_id(
               entity_type,
               entity_id,
               state["resource"],
               state["amount"],
               state["as_of_date"],
               state["currency"],
               source_system,
               source_id
             ),
         true <-
           locator_source_id ==
             source_id(entity_type, entity_id, Date.from_iso8601!(state["as_of_date"])),
         true <- digest == Digest.component("opening-balance-command-state", state) do
      true
    else
      _invalid -> false
    end
  rescue
    ArgumentError -> false
  end

  def valid_source_evidence?(_evidence), do: false

  @doc "Returns the deterministic target locator for one opening-balance occurrence."
  @spec source_locator(entity_type(), Ecto.UUID.t(), Date.t()) :: map()
  def source_locator(entity_type, entity_id, %Date{} = as_of_date)
      when entity_type in [:customer, :vendor] and is_binary(entity_id) do
    %{
      "connection_id" => nil,
      "source_id" => source_id(Atom.to_string(entity_type), entity_id, as_of_date),
      "source_system" => @source_system
    }
  end

  @impl ResourceAtomicCompanion
  def prepare_atomic(
        %__MODULE__{} = occurrence,
        %MutationContext{} = context,
        %{input_payload: payload, target_locator: locator, opts: opts}
      ) do
    with :ok <- validate_context(occurrence, context),
         :ok <- validate_atomic_claim(occurrence, payload, locator, opts),
         {:ok, entity, account} <- lock_authority(occurrence),
         state <-
           evidence_state(
             occurrence.tenant_id,
             occurrence.entity_type,
             entity,
             occurrence.resource,
             occurrence.amount,
             occurrence.as_of_date,
             occurrence.currency,
             account
           ),
         true <- build_source_evidence(state) == occurrence.source_evidence do
      {:ok, %{account: account, entity: entity}}
    else
      false -> {:error, :opening_balance_authority_changed}
      {:error, _reason} = error -> error
    end
  end

  def prepare_atomic(_occurrence, _context, _claim),
    do: {:error, :opening_balance_atomic_companion_invalid}

  @impl ResourceAtomicCompanion
  def complete_atomic(%__MODULE__{}, %{account: %Account{}, entity: entity}, effect)
      when is_struct(entity) and is_map(effect),
      do: {:ok, effect}

  def complete_atomic(_occurrence, _state, _effect),
    do: {:error, :opening_balance_atomic_companion_invalid}

  @impl ResourceAtomicCompanion
  def source_evidence(%__MODULE__{source_evidence: source_evidence}), do: source_evidence

  @impl ResourceAtomicCompanion
  def group_kind(%__MODULE__{}), do: :system

  defp read_authority(tenant_id, entity_type, entity_id) do
    TenantContext.with(tenant_id, fn ->
      read_authority_in_tenant(tenant_id, entity_type, entity_id)
    end)
  end

  defp read_authority_in_tenant(tenant_id, entity_type, entity_id) do
    Repo.with_tenant(tenant_id, fn ->
      read_authority_rows(tenant_id, entity_type, entity_id)
    end)
  end

  defp read_authority_rows(tenant_id, entity_type, entity_id) do
    with {:ok, entity} <- fetch_entity(tenant_id, entity_type, entity_id),
         {:ok, account} <- fetch_account(tenant_id) do
      {:ok, entity, account}
    end
  end

  defp lock_authority(occurrence) do
    with {:ok, entity} <-
           occurrence.entity_type
           |> entity_resource()
           |> where(
             [entity],
             entity.tenant_id == ^occurrence.tenant_id and entity.id == ^occurrence.entity_id
           )
           |> lock("FOR UPDATE")
           |> Repo.one()
           |> required(:opening_balance_entity_missing),
         {:ok, account} <-
           Account
           |> where(
             [account],
             account.tenant_id == ^occurrence.tenant_id and
               account.id == ^occurrence.account_id and
               account.slot == "opening_balance_equity" and account.active == true
           )
           |> lock("FOR UPDATE")
           |> Repo.one()
           |> required(:opening_balance_account_changed) do
      {:ok, entity, account}
    end
  end

  defp fetch_entity(tenant_id, entity_type, entity_id) do
    entity_type
    |> entity_resource()
    |> where([entity], entity.tenant_id == ^tenant_id and entity.id == ^entity_id)
    |> Repo.one()
    |> required(:opening_balance_entity_missing)
  end

  defp fetch_account(tenant_id) do
    Account
    |> where(
      [account],
      account.tenant_id == ^tenant_id and account.slot == "opening_balance_equity" and
        account.active == true
    )
    |> Repo.one()
    |> required(:opening_balance_account_missing)
  end

  defp required(nil, reason), do: {:error, reason}
  defp required(value, _reason), do: {:ok, value}

  defp authenticate_existing_target(tenant_id, resource, state, source_evidence) do
    with {:ok, spec} <- GlMutationRegistry.fetch_provenance_spec(resource) do
      TenantContext.with(tenant_id, fn ->
        authenticate_existing_target_in_tenant(tenant_id, spec, state, source_evidence)
      end)
    end
  end

  defp authenticate_existing_target_in_tenant(tenant_id, spec, state, source_evidence) do
    Repo.with_tenant(tenant_id, fn ->
      case spec.adapter().locate_document(tenant_id, state["source_locator"]) do
        nil -> :ok
        document -> authenticate_target_evidence(tenant_id, document.id, source_evidence)
      end
    end)
  end

  defp authenticate_target_evidence(tenant_id, document_id, source_evidence) do
    evidences =
      CanonicalMutation
      |> where(
        [mutation],
        mutation.tenant_id == ^tenant_id and mutation.document_id == ^document_id
      )
      |> Repo.all()
      |> Enum.map(&get_in(&1.command, ["source_evidence"]))
      |> Enum.filter(
        &match?(
          %{"kind" => "opening_balance_command", "schema_version" => 1},
          &1
        )
      )
      |> Enum.uniq()

    case evidences do
      [^source_evidence] -> :ok
      [] -> {:error, :opening_balance_existing_target_unattributed}
      _other -> {:error, :opening_balance_target_command_conflict}
    end
  end

  defp mutation_context(state) do
    source_command = state["source_command"]
    entity = state["entity"]
    command_key = source_command["command_id"]

    MutationContext.for_system(state["tenant_id"],
      initiator_id: entity["entity_id"],
      executor_id: @executor_id,
      executor_version: @executor_version,
      executor_digest:
        Digest.component("opening-balance-executor", %{
          "evidence_schema_version" => @evidence_schema_version,
          "executor_id" => @executor_id,
          "executor_version" => @executor_version,
          "source_locator_rule" => "entity_type+entity_uuid+as_of_date"
        }),
      idempotency_scope: "opening-balance:#{entity["entity_type"]}:#{entity["entity_id"]}",
      idempotency_key: command_key,
      correlation_id: command_key,
      accepted_at: parse_datetime!(entity["inserted_at"])
    )
  end

  defp evidence_state(
         tenant_id,
         entity_type,
         entity,
         resource,
         amount,
         as_of_date,
         currency,
         account
       ) do
    entity_type = Atom.to_string(entity_type)

    %{
      "amount" => decimal_string(amount),
      "as_of_date" => Date.to_iso8601(as_of_date),
      "currency" => currency,
      "entity" => %{
        "entity_id" => entity.id,
        "entity_type" => entity_type,
        "inserted_at" => canonical_datetime(entity.inserted_at),
        "source_id" => entity.source_id,
        "source_system" => entity.source_system,
        "tenant_id" => entity.tenant_id
      },
      "opening_balance_account" => %{
        "account_id" => account.id,
        "active" => account.active,
        "slot" => account.slot,
        "tenant_id" => account.tenant_id,
        "type" => account.type
      },
      "resource" => Atom.to_string(resource),
      "source_command" => %{
        "command_id" =>
          source_command_id(
            entity_type,
            entity.id,
            Atom.to_string(resource),
            decimal_string(amount),
            Date.to_iso8601(as_of_date),
            currency,
            entity.source_system,
            entity.source_id
          ),
        "command_type" => "#{entity_type}_create",
        "schema_version" => 1
      },
      "source_locator" =>
        source_locator(
          if(entity_type == "customer", do: :customer, else: :vendor),
          entity.id,
          as_of_date
        )
        |> Map.delete("connection_id"),
      "stable_line_id" => @stable_line_id,
      "tenant_id" => tenant_id
    }
  end

  defp build_source_evidence(state) do
    %{
      "digest" => Digest.component("opening-balance-command-state", state),
      "digest_codec_version" => 1,
      "kind" => "opening_balance_command",
      "schema_version" => @evidence_schema_version,
      "state" => state
    }
  end

  defp occurrence_payload(state) do
    amount = state["amount"]
    as_of_date = state["as_of_date"]
    entity_id = get_in(state, ["entity", "entity_id"])
    entity_type = get_in(state, ["entity", "entity_type"])
    resource = state["resource"]
    source_locator = state["source_locator"]

    common = %{
      "approval_status" => "approved",
      "currency" => state["currency"],
      "document_date" => as_of_date,
      "document_number" => document_number(entity_type, entity_id, as_of_date),
      "effective_date" => as_of_date,
      "id" => source_locator["source_id"],
      "lines" => [
        %{
          "account_id" => get_in(state, ["opening_balance_account", "account_id"]),
          "amount" => amount,
          "currency" => state["currency"],
          "description" => "Opening balance",
          "line_key" => @stable_line_id,
          "line_ref" => @stable_line_id,
          "line_type" => "line_item"
        }
      ],
      "metadata" => %{
        "opening_balance" => true,
        "opening_balance_source_command_id" => get_in(state, ["source_command", "command_id"])
      },
      "source_id" => source_locator["source_id"],
      "source_system" => source_locator["source_system"],
      "status" => "approved",
      "total_amount" => amount
    }

    case resource do
      "invoice" ->
        Map.merge(common, %{
          "amount_paid" => "0",
          "balance_due" => amount,
          "customer_id" => entity_id,
          "invoice_id" => source_locator["source_id"],
          "payment_status" => "unpaid"
        })

      "credit_memo" ->
        Map.merge(common, %{
          "amount_applied" => "0",
          "amount_remaining" => amount,
          "application_status" => "open",
          "customer_id" => entity_id,
          "issued_at" => "#{as_of_date}T00:00:00Z",
          "memo_id" => source_locator["source_id"],
          "status" => "open"
        })

      "vendor_bill" ->
        Map.merge(common, %{
          "amount_paid" => "0",
          "amount_remaining" => amount,
          "bill_date" => as_of_date,
          "bill_id" => source_locator["source_id"],
          "payment_status" => "unpaid",
          "vendor_id" => entity_id
        })

      "vendor_credit" ->
        Map.merge(common, %{
          "amount_applied" => "0",
          "amount_remaining" => amount,
          "application_status" => "open",
          "credit_id" => source_locator["source_id"],
          "credit_date" => as_of_date,
          "status" => "open",
          "vendor_id" => entity_id
        })
    end
  end

  defp validate_context(occurrence, context) do
    state = occurrence.source_evidence["state"]
    expected = mutation_context(state)

    fields = [
      :tenant_id,
      :group_kind,
      :initiator_kind,
      :initiator_id,
      :executor_kind,
      :executor_id,
      :executor_version,
      :executor_digest,
      :idempotency_scope,
      :idempotency_key,
      :correlation_id,
      :accepted_at
    ]

    if Map.take(context, fields) == Map.take(expected, fields),
      do: :ok,
      else: {:error, :opening_balance_mutation_context_invalid}
  end

  defp validate_atomic_claim(occurrence, payload, locator, opts) do
    expected_locator =
      source_locator(occurrence.entity_type, occurrence.entity_id, occurrence.as_of_date)

    cond do
      Keyword.get(opts, :source_evidence) != occurrence.source_evidence ->
        {:error, :opening_balance_source_evidence_mismatch}

      not valid_source_evidence?(occurrence.source_evidence) ->
        {:error, :opening_balance_source_evidence_invalid}

      locator != expected_locator ->
        {:error, :opening_balance_locator_mismatch}

      Map.take(payload, ["source_system", "source_id"]) !=
          Map.take(expected_locator, ["source_system", "source_id"]) ->
        {:error, :opening_balance_payload_locator_mismatch}

      true ->
        validate_payload_binding(occurrence, payload)
    end
  end

  defp validate_payload_binding(occurrence, payload) do
    expected_amount = decimal_string(occurrence.amount)
    expected_date = Date.to_iso8601(occurrence.as_of_date)

    entity_field =
      if occurrence.entity_type == :customer,
        do: "customer_id",
        else: "vendor_id"

    expected = %{
      "account_id" => occurrence.account_id,
      "amount" => expected_amount,
      "currency" => occurrence.currency,
      "document_date" => expected_date,
      "effective_date" => expected_date,
      "entity_id" => occurrence.entity_id,
      "line_key" => @stable_line_id,
      "total_amount" => expected_amount
    }

    if opening_payload_projection(payload, entity_field) == expected,
      do: :ok,
      else: {:error, :opening_balance_payload_authority_mismatch}
  end

  defp opening_payload_projection(payload, entity_field) do
    line =
      case Map.get(payload, "lines") do
        [line] when is_map(line) -> line
        _invalid -> %{}
      end

    %{
      "account_id" => Map.get(line, "account_id"),
      "amount" => Map.get(line, "amount"),
      "currency" => Map.get(payload, "currency"),
      "document_date" => Map.get(payload, "document_date"),
      "effective_date" => Map.get(payload, "effective_date"),
      "entity_id" => Map.get(payload, entity_field),
      "line_key" => Map.get(line, "line_key"),
      "total_amount" => Map.get(payload, "total_amount")
    }
  end

  defp event_key(state) do
    "opening-balance:#{state["resource"]}:#{get_in(state, ["source_command", "command_id"])}:" <>
      state["as_of_date"]
  end

  defp source_command_id(
         entity_type,
         entity_id,
         resource,
         amount,
         as_of_date,
         currency,
         source_system,
         source_id
       ) do
    digest =
      Digest.component("opening-balance-source-command", %{
        "amount" => amount,
        "as_of_date" => as_of_date,
        "currency" => currency,
        "entity_id" => entity_id,
        "entity_type" => entity_type,
        "resource" => resource,
        "source_id" => source_id,
        "source_system" => source_system
      })

    "opening-balance-command:#{digest}"
  end

  defp source_id(entity_type, entity_id, %Date{} = as_of_date),
    do: "opening-balance:#{entity_type}:#{entity_id}:#{Date.to_iso8601(as_of_date)}"

  defp document_number(entity_type, entity_id, as_of_date) do
    digest =
      Digest.component("opening-balance-document-number", %{
        "as_of_date" => as_of_date,
        "entity_id" => entity_id,
        "entity_type" => entity_type
      })

    "OB-" <> String.upcase(String.slice(digest, 0, 16))
  end

  defp resource_entity("invoice"), do: "customer"
  defp resource_entity("credit_memo"), do: "customer"
  defp resource_entity("vendor_bill"), do: "vendor"
  defp resource_entity("vendor_credit"), do: "vendor"
  defp resource_entity(_resource), do: nil

  defp entity_resource(:customer), do: Customer
  defp entity_resource(:vendor), do: Vendor

  defp cast_uuid(value, reason) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, reason}
    end
  end

  defp uuid?(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid == value
      :error -> false
    end
  end

  defp positive_decimal(value) do
    case Decimal.cast(value) do
      {:ok, decimal} ->
        if Decimal.gt?(decimal, 0),
          do: {:ok, decimal},
          else: {:error, :opening_balance_amount_invalid}

      :error ->
        {:error, :opening_balance_amount_invalid}
    end
  end

  defp valid_date(%Date{} = date), do: {:ok, date}
  defp valid_date(_date), do: {:error, :opening_balance_as_of_date_invalid}

  defp valid_currency(currency) when is_binary(currency) do
    case currency |> String.trim() |> String.upcase() do
      "" -> {:error, :opening_balance_currency_invalid}
      normalized -> {:ok, normalized}
    end
  end

  defp valid_currency(_currency), do: {:error, :opening_balance_currency_invalid}

  defp valid_decimal_string?(value) when is_binary(value) do
    case Decimal.cast(value) do
      {:ok, decimal} -> Decimal.gt?(decimal, 0) and decimal_string(decimal) == value
      :error -> false
    end
  end

  defp valid_decimal_string?(_value), do: false

  defp valid_date_string?(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> Date.to_iso8601(date) == value
      {:error, _reason} -> false
    end
  end

  defp valid_date_string?(_value), do: false

  defp valid_datetime_string?(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, 0} -> DateTime.to_iso8601(datetime) == value
      {:ok, %DateTime{}, _offset} -> false
      {:error, _reason} -> false
    end
  end

  defp valid_datetime_string?(_value), do: false

  defp valid_currency_string?(value) when is_binary(value),
    do: value != "" and value == String.trim(value) and value == String.upcase(value)

  defp valid_currency_string?(_value), do: false

  defp decimal_string(%Decimal{} = decimal),
    do: decimal |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp canonical_datetime(%DateTime{} = datetime), do: DateTime.to_iso8601(datetime)

  defp parse_datetime!(datetime) do
    {:ok, parsed, 0} = DateTime.from_iso8601(datetime)
    parsed
  end
end
