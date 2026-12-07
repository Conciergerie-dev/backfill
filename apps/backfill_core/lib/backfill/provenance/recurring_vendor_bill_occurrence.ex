# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.RecurringVendorBillOccurrence do
  @moduledoc """
  Trusted identity, evidence, and atomic template advancement for one scheduled VendorBill.

  Scheduler arguments identify the immutable occurrence. The template snapshot is
  re-authenticated under a row lock inside `ResourceWriter`; payload metadata is
  retained as evidence but never selects tenant, group, event, or target authority.
  """

  import Ecto.Query

  alias Backfill.Domains.Finance

  alias Backfill.Provenance.{
    Digest,
    InvoiceLineIdentity,
    MutationContext,
    MutationEventContext,
    ResourceAtomicCompanion,
    ResourcePropagation
  }

  alias Backfill.Provenance.Adapters.VendorBill, as: VendorBillAdapter
  alias Backfill.Provenance.Specs.VendorBill, as: VendorBillSpec
  alias Backfill.RecurringTemplates.Schedule
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    LedgerMutationGroup
  }

  alias Backfill.Resources.Finance.RecurringTemplate

  @job_schema_version 1
  @evidence_schema_version 1
  @executor_version "recurring-vendor-bill-v1"
  @executor_id "recurring-template-vendor-bill"
  @source_system "recurring_template"
  @evidence_key "recurring_template_evidence"
  @legacy_after_save_reason "after_save_hook_legacy_unsupported"
  @evidence_keys ~w(digest digest_codec_version kind schema_version state)
  @state_keys ~w(
    end_date end_type entity_type last_run_at max_occurrences mode next_run_at
    occurrence_count payload schedule scheduled_at source_locator source_locator_rule
    start_date template_active template_id tenant_id timezone
  )

  @behaviour ResourceAtomicCompanion

  @enforce_keys [
    :tenant_id,
    :template_id,
    :scheduled_at,
    :template_digest,
    :source_evidence
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          tenant_id: Ecto.UUID.t(),
          template_id: Ecto.UUID.t(),
          scheduled_at: DateTime.t(),
          template_digest: String.t(),
          source_evidence: map()
        }

  @doc "Returns the schema version for scheduler-owned occurrence arguments."
  @spec job_schema_version() :: pos_integer()
  def job_schema_version, do: @job_schema_version

  @doc "Builds immutable, JSON-safe scheduler arguments for an VendorBill template."
  @spec job_args(RecurringTemplate.t()) :: map()
  def job_args(
        %RecurringTemplate{
          id: template_id,
          tenant_id: tenant_id,
          entity_type: entity_type,
          next_run_at: %DateTime{} = scheduled_at
        } = template
      )
      when entity_type in [:vendor_bill, "vendor_bill"] do
    %{
      "entity_type" => "vendor_bill",
      "schema_version" => @job_schema_version,
      "scheduled_at" => canonical_datetime(scheduled_at),
      "template_digest" =>
        template
        |> template_state(scheduled_at)
        |> build_source_evidence()
        |> Map.fetch!("digest"),
      "template_id" => template_id,
      "tenant_id" => tenant_id
    }
  end

  @doc """
  Resolves an occurrence to its original accepted command or a current template snapshot.

  This read is advisory. The returned companion performs the authoritative row-lock
  authentication in the shared writer transaction.
  """
  @spec prepare(map(), map()) ::
          {:ok,
           %{
             atomic_companion: t(),
             mutation_context: MutationContext.t(),
             mutation_event: Backfill.Provenance.MutationEventContext.t(),
             payload: map(),
             source_evidence: map()
           }}
          | {:error, term()}
  def prepare(%{id: tenant_id}, args) when is_binary(tenant_id) and is_map(args) do
    with {:ok, identity} <- parse_identity(tenant_id, args),
         context <- mutation_context(identity),
         {:ok, payload, source_evidence, acceptance} <-
           accepted_or_current(identity, context),
         {:ok, event} <- event_context(context, identity, payload, acceptance) do
      {:ok,
       %{
         atomic_companion: %__MODULE__{
           tenant_id: tenant_id,
           template_id: identity.template_id,
           scheduled_at: identity.scheduled_at,
           template_digest: identity.template_digest,
           source_evidence: source_evidence
         },
         mutation_context: context,
         mutation_event: event,
         payload: payload,
         source_evidence: source_evidence
       }}
    end
  rescue
    Ecto.MultipleResultsError ->
      {:error, :recurring_vendor_bill_target_ambiguous}

    error in ArgumentError ->
      {:error, {:invalid_recurring_vendor_bill_occurrence, Exception.message(error)}}
  end

  def prepare(_tenant, _args), do: {:error, :recurring_vendor_bill_occurrence_identity_required}

  @doc "Locks and authenticates the template before a new shared-writer effect."
  @impl ResourceAtomicCompanion
  @spec prepare_atomic(t(), MutationContext.t(), map()) ::
          {:ok, %{template: RecurringTemplate.t()}} | {:error, term()}
  def prepare_atomic(
        %__MODULE__{} = occurrence,
        %MutationContext{} = context,
        %{input_payload: payload, target_locator: locator, opts: opts}
      ) do
    with :ok <- validate_context(occurrence, context),
         :ok <- validate_atomic_claim(occurrence, payload, locator, opts),
         %RecurringTemplate{} = template <- lock_template(occurrence),
         :ok <- validate_locked_template(template, occurrence) do
      {:ok, %{template: template}}
    else
      nil -> {:error, :recurring_vendor_bill_template_missing}
      {:error, _reason} = error -> error
    end
  end

  def prepare_atomic(_occurrence, _context, _claim),
    do: {:error, :recurring_vendor_bill_atomic_companion_invalid}

  @doc "Advances the locked template in the same transaction as the VendorBill effect."
  @impl ResourceAtomicCompanion
  @spec complete_atomic(t(), map(), map()) :: {:ok, map()} | {:error, term()}
  def complete_atomic(
        %__MODULE__{} = occurrence,
        %{template: template},
        effect
      )
      when is_map(effect) do
    now = DateTime.utc_now()

    next_run_at =
      Schedule.next_future_run(
        template.schedule,
        occurrence.scheduled_at,
        now
      )

    case Finance.record_recurring_run(
           template,
           %{last_run_at: occurrence.scheduled_at, next_run_at: next_run_at},
           tenant: occurrence.tenant_id,
           authorize?: false,
           return_notifications?: true
         ) do
      {:ok, advanced, notifications} ->
        with true <- advanced.occurrence_count == template.occurrence_count + 1,
             true <- DateTime.compare(advanced.last_run_at, occurrence.scheduled_at) == :eq do
          {:ok,
           Map.update(
             effect,
             :notifications,
             notifications,
             &(&1 ++ notifications)
           )}
        else
          false -> {:error, :recurring_vendor_bill_template_advance_mismatch}
        end

      {:error, reason} ->
        {:error, {:recurring_vendor_bill_template_advance_failed, reason}}
    end
  end

  def complete_atomic(_occurrence, _state, _effect),
    do: {:error, :recurring_vendor_bill_atomic_companion_invalid}

  @impl ResourceAtomicCompanion
  def source_evidence(%__MODULE__{source_evidence: source_evidence}), do: source_evidence

  @impl ResourceAtomicCompanion
  def group_kind(%__MODULE__{}), do: :system

  @doc "Returns the stable VendorBill locator for one logical scheduled occurrence."
  @spec source_locator(Ecto.UUID.t(), DateTime.t()) :: map()
  def source_locator(template_id, %DateTime{} = scheduled_at) when is_binary(template_id) do
    %{
      "connection_id" => nil,
      "source_id" => "recurring-#{template_id}-#{DateTime.to_unix(scheduled_at, :microsecond)}",
      "source_system" => @source_system
    }
  end

  @doc "Returns whether evidence is a self-authenticating v1 VendorBill template occurrence."
  @spec valid_source_evidence?(term()) :: boolean()
  def valid_source_evidence?(
        %{
          "digest" => digest,
          "digest_codec_version" => 1,
          "kind" => "recurring_vendor_bill_template",
          "schema_version" => @evidence_schema_version,
          "state" => state
        } = evidence
      )
      when is_binary(digest) and is_map(state) do
    with true <- Enum.sort(Map.keys(evidence)) == @evidence_keys,
         true <- Enum.sort(Map.keys(state)) == @state_keys,
         true <- state["entity_type"] == "vendor_bill",
         true <- state["template_active"] == true,
         true <- state["mode"] in ["scheduled", "reminder"],
         true <- state["timezone"] == "Etc/UTC",
         true <- state["source_locator_rule"] == "template_uuid+scheduled_at_microseconds",
         true <- normalized_uuid?(state["tenant_id"]),
         true <- normalized_uuid?(state["template_id"]),
         true <- valid_datetime?(state["scheduled_at"]),
         true <- state["next_run_at"] == state["scheduled_at"],
         true <- valid_optional_datetime?(state["last_run_at"]),
         true <- valid_optional_date?(state["start_date"]),
         true <- valid_optional_date?(state["end_date"]),
         true <- is_integer(state["occurrence_count"]) and state["occurrence_count"] >= 0,
         true <- is_map(state["payload"]),
         true <- is_binary(state["schedule"]) and state["schedule"] != "",
         locator when is_map(locator) <- state["source_locator"],
         true <- Enum.sort(Map.keys(locator)) == ~w(connection_id source_id source_system),
         {:ok, scheduled_at, 0} <- DateTime.from_iso8601(state["scheduled_at"]),
         true <-
           locator == source_locator(state["template_id"], scheduled_at),
         true <-
           digest == Digest.component("recurring-vendor-bill-template-state", state) do
      true
    else
      _invalid -> false
    end
  end

  def valid_source_evidence?(_evidence), do: false

  defp parse_identity(tenant_id, %{
         "entity_type" => "vendor_bill",
         "schema_version" => @job_schema_version,
         "scheduled_at" => scheduled_at,
         "template_digest" => template_digest,
         "template_id" => template_id,
         "tenant_id" => tenant_id
       })
       when is_binary(template_id) and is_binary(scheduled_at) and
              is_binary(template_digest) do
    with {:ok, _tenant_uuid} <- Ecto.UUID.cast(tenant_id),
         {:ok, _template_uuid} <- Ecto.UUID.cast(template_id),
         {:ok, parsed, 0} <- DateTime.from_iso8601(scheduled_at),
         true <- Regex.match?(~r/\A[0-9a-f]{64}\z/, template_digest) do
      {:ok,
       %{
         tenant_id: tenant_id,
         template_id: template_id,
         scheduled_at: parsed,
         template_digest: template_digest
       }}
    else
      _invalid -> {:error, :recurring_vendor_bill_occurrence_identity_invalid}
    end
  end

  defp parse_identity(_tenant_id, _args),
    do: {:error, :recurring_vendor_bill_occurrence_identity_required}

  defp mutation_context(identity) do
    MutationContext.for_system(identity.tenant_id,
      initiator_id: identity.template_id,
      executor_id: @executor_id,
      executor_version: @executor_version,
      executor_digest:
        Digest.component("recurring-vendor-bill-executor", %{
          "evidence_schema_version" => @evidence_schema_version,
          "executor_id" => @executor_id,
          "executor_version" => @executor_version,
          "job_schema_version" => @job_schema_version,
          "source_locator_rule" => "template_uuid+scheduled_at_microseconds"
        }),
      idempotency_scope: "recurring-template-vendor-bill:#{identity.template_id}",
      idempotency_key: canonical_datetime(identity.scheduled_at),
      correlation_id: event_key(identity),
      accepted_at: identity.scheduled_at
    )
  end

  defp accepted_or_current(identity, context) do
    case accepted_mutation(context, identity) do
      {:ok, mutation} ->
        mutation
        |> accepted_command(identity)
        |> tag_command(:covered)

      :not_found ->
        accepted_legacy_or_current(identity)

      {:error, _reason} = error ->
        error
    end
  end

  defp accepted_mutation(context, identity) do
    group_attrs = MutationContext.to_group_attributes(context)
    event_scope = "#{context.idempotency_scope}:vendor_bill"
    {_scope, event_key_hash} = Digest.idempotency(event_scope, event_key(identity))

    Repo.with_tenant(identity.tenant_id, fn ->
      group =
        LedgerMutationGroup
        |> where(
          [group],
          group.tenant_id == ^identity.tenant_id and
            group.idempotency_scope == ^group_attrs.idempotency_scope and
            group.idempotency_key_hash == ^group_attrs.idempotency_key_hash
        )
        |> Repo.one()

      authenticate_accepted_group(
        group,
        group_attrs.request_digest,
        identity.tenant_id,
        event_scope,
        event_key_hash
      )
    end)
  end

  defp accepted_command(
         %CanonicalMutation{
           document_type: "finance.vendor_bill",
           command: %{
             "input_payload" => accepted_payload,
             "source_evidence" => source_evidence
           }
         },
         identity
       ) do
    with :ok <- validate_source_evidence(source_evidence, identity),
         true <- payload_evidence(accepted_payload) == source_evidence do
      payload =
        source_evidence["state"]
        |> occurrence_payload(source_evidence)

      {:ok, payload, source_evidence}
    else
      false -> {:error, :recurring_vendor_bill_evidence_mismatch}
      {:error, _reason} = error -> error
    end
  end

  defp accepted_command(%CanonicalMutation{}, _identity),
    do: {:error, :recurring_vendor_bill_accepted_command_invalid}

  defp accepted_legacy_version(identity) do
    locator = source_locator(identity.template_id, identity.scheduled_at)

    Repo.with_tenant(identity.tenant_id, fn ->
      case VendorBillAdapter.locate_document(identity.tenant_id, locator) do
        nil ->
          :not_found

        vendor_bill ->
          accepted_legacy_versions(identity, vendor_bill.id)
      end
    end)
  end

  defp accepted_legacy_command(%CanonicalVersion{payload: payload}, identity) do
    source_evidence = payload_evidence(payload)

    with :ok <- validate_source_evidence(source_evidence, identity) do
      occurrence_payload =
        source_evidence["state"]
        |> occurrence_payload(source_evidence)

      {:ok, occurrence_payload, source_evidence}
    end
  end

  defp current_command(identity) do
    case Finance.get_recurring_template(identity.template_id,
           tenant: identity.tenant_id,
           authorize?: false
         ) do
      {:ok, %RecurringTemplate{} = template} ->
        current_template_command(template, identity)

      {:error, _reason} ->
        {:error, :recurring_vendor_bill_template_missing}
    end
  end

  defp validate_atomic_claim(occurrence, payload, locator, opts) do
    cond do
      Keyword.get(opts, :source_evidence) != occurrence.source_evidence ->
        {:error, :recurring_vendor_bill_source_evidence_mismatch}

      locator != source_locator(occurrence.template_id, occurrence.scheduled_at) ->
        {:error, :recurring_vendor_bill_locator_mismatch}

      payload_evidence(payload) != occurrence.source_evidence ->
        {:error, :recurring_vendor_bill_payload_evidence_mismatch}

      true ->
        expected =
          occurrence.source_evidence["state"]
          |> occurrence_payload(occurrence.source_evidence)

        if payload_authority_projection(payload) == payload_authority_projection(expected),
          do: :ok,
          else: {:error, :recurring_vendor_bill_payload_authority_mismatch}
    end
  end

  defp accepted_legacy_or_current(identity) do
    case accepted_legacy_version(identity) do
      {:ok, version} ->
        version
        |> accepted_legacy_command(identity)
        |> tag_command(:legacy)

      :not_found ->
        identity
        |> current_command()
        |> tag_command(:current)

      {:error, _reason} = error ->
        error
    end
  end

  defp tag_command({:ok, payload, source_evidence}, acceptance),
    do: {:ok, payload, source_evidence, acceptance}

  defp tag_command({:error, _reason} = error, _acceptance), do: error

  defp authenticate_accepted_group(
         nil,
         _request_digest,
         _tenant_id,
         _event_scope,
         _event_key_hash
       ),
       do: :not_found

  defp authenticate_accepted_group(
         %LedgerMutationGroup{request_digest: request_digest} = group,
         request_digest,
         tenant_id,
         event_scope,
         event_key_hash
       ) do
    case CanonicalMutation
         |> where(
           [mutation],
           mutation.tenant_id == ^tenant_id and
             mutation.mutation_group_id == ^group.id and
             mutation.event_idempotency_scope == ^event_scope and
             mutation.event_idempotency_key_hash == ^event_key_hash
         )
         |> Repo.one() do
      nil -> {:error, :recurring_vendor_bill_group_incomplete}
      mutation -> {:ok, mutation}
    end
  end

  defp authenticate_accepted_group(
         %LedgerMutationGroup{},
         _request_digest,
         _tenant_id,
         _event_scope,
         _event_key_hash
       ),
       do: {:error, :group_idempotency_conflict}

  defp accepted_legacy_versions(identity, document_id) do
    versions =
      CanonicalVersion
      |> where(
        [version],
        version.tenant_id == ^identity.tenant_id and
          version.document_id == ^document_id and
          version.provenance_coverage_reason == ^@legacy_after_save_reason and
          not is_nil(version.legacy_event_claim_digest)
      )
      |> Repo.all()
      |> Enum.filter(fn version ->
        validate_source_evidence(payload_evidence(version.payload), identity) == :ok
      end)

    case versions do
      [version] -> {:ok, version}
      [] -> {:error, :recurring_vendor_bill_existing_target_unattributed}
      [_first | _rest] -> {:error, :recurring_vendor_bill_target_ambiguous}
    end
  end

  defp current_template_command(template, identity) do
    with :ok <- validate_current_template(template, identity) do
      state = template_state(template, identity.scheduled_at)
      source_evidence = build_source_evidence(state)

      if source_evidence["digest"] == identity.template_digest do
        {:ok, occurrence_payload(state, source_evidence), source_evidence}
      else
        {:error, :recurring_vendor_bill_template_changed}
      end
    end
  end

  defp validate_current_template(template, identity) do
    cond do
      template.tenant_id != identity.tenant_id ->
        {:error, :recurring_vendor_bill_template_tenant_mismatch}

      template.entity_type not in [:vendor_bill, "vendor_bill"] ->
        {:error, :recurring_vendor_bill_template_entity_mismatch}

      template.active != true ->
        {:error, :recurring_vendor_bill_template_inactive}

      not same_datetime?(template.next_run_at, identity.scheduled_at) ->
        {:error, :recurring_vendor_bill_occurrence_stale}

      true ->
        :ok
    end
  end

  defp validate_locked_template(template, occurrence) do
    with :ok <-
           validate_current_template(template, %{
             tenant_id: occurrence.tenant_id,
             template_id: occurrence.template_id,
             scheduled_at: occurrence.scheduled_at,
             template_digest: occurrence.template_digest
           }),
         state <- template_state(template, occurrence.scheduled_at),
         true <- build_source_evidence(state) == occurrence.source_evidence do
      :ok
    else
      false -> {:error, :recurring_vendor_bill_template_changed}
      {:error, _reason} = error -> error
    end
  end

  defp validate_context(occurrence, context) do
    expected =
      mutation_context(%{
        tenant_id: occurrence.tenant_id,
        template_id: occurrence.template_id,
        scheduled_at: occurrence.scheduled_at,
        template_digest: occurrence.template_digest
      })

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
      else: {:error, :recurring_vendor_bill_mutation_context_invalid}
  end

  defp event_context(context, identity, _payload, :legacy) do
    {:ok,
     MutationEventContext.new!(context,
       event_idempotency_scope: "#{context.idempotency_scope}:#{VendorBillSpec.event_scope()}",
       event_idempotency_key: event_key(identity),
       group_ordinal: 1,
       accepted_at: identity.scheduled_at
     )}
  end

  defp event_context(context, identity, payload, acceptance)
       when acceptance in [:covered, :current] do
    ResourcePropagation.event_context(
      :vendor_bill,
      context,
      payload,
      event_key(identity)
    )
  end

  defp validate_source_evidence(
         %{
           "digest" => digest,
           "digest_codec_version" => 1,
           "kind" => "recurring_vendor_bill_template",
           "schema_version" => @evidence_schema_version,
           "state" =>
             %{
               "scheduled_at" => scheduled_at,
               "source_locator" => locator,
               "template_id" => template_id,
               "tenant_id" => tenant_id
             } = state
         },
         identity
       ) do
    expected_locator = evidence_locator(identity.template_id, identity.scheduled_at)

    cond do
      not valid_source_evidence?(%{
        "digest" => digest,
        "digest_codec_version" => 1,
        "kind" => "recurring_vendor_bill_template",
        "schema_version" => @evidence_schema_version,
        "state" => state
      }) ->
        {:error, :recurring_vendor_bill_source_evidence_invalid}

      tenant_id != identity.tenant_id ->
        {:error, :recurring_vendor_bill_evidence_tenant_mismatch}

      template_id != identity.template_id ->
        {:error, :recurring_vendor_bill_evidence_template_mismatch}

      digest != identity.template_digest ->
        {:error, :recurring_vendor_bill_template_changed}

      scheduled_at != canonical_datetime(identity.scheduled_at) ->
        {:error, :recurring_vendor_bill_evidence_occurrence_mismatch}

      locator != expected_locator ->
        {:error, :recurring_vendor_bill_evidence_locator_mismatch}

      digest != Digest.component("recurring-vendor-bill-template-state", state) ->
        {:error, :recurring_vendor_bill_evidence_digest_mismatch}

      true ->
        :ok
    end
  end

  defp validate_source_evidence(_source_evidence, _identity),
    do: {:error, :recurring_vendor_bill_source_evidence_invalid}

  defp lock_template(occurrence) do
    RecurringTemplate
    |> where(
      [template],
      template.tenant_id == ^occurrence.tenant_id and
        template.id == ^occurrence.template_id
    )
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  defp template_state(template, scheduled_at) do
    %{
      "end_date" => date_string(template.end_date),
      "end_type" => atom_string(template.end_type),
      "entity_type" => atom_string(template.entity_type),
      "last_run_at" => datetime_string(template.last_run_at),
      "max_occurrences" => template.max_occurrences,
      "mode" => atom_string(template.mode),
      "next_run_at" => datetime_string(template.next_run_at),
      "occurrence_count" => template.occurrence_count,
      "payload" => stringify_keys(template.payload),
      "schedule" => template.schedule,
      "scheduled_at" => canonical_datetime(scheduled_at),
      "source_locator" => evidence_locator(template.id, scheduled_at),
      "source_locator_rule" => "template_uuid+scheduled_at_microseconds",
      "start_date" => date_string(template.start_date),
      "template_active" => template.active,
      "template_id" => template.id,
      "tenant_id" => template.tenant_id,
      "timezone" => "Etc/UTC"
    }
  end

  defp build_source_evidence(state) do
    %{
      "digest" => Digest.component("recurring-vendor-bill-template-state", state),
      "digest_codec_version" => 1,
      "kind" => "recurring_vendor_bill_template",
      "schema_version" => @evidence_schema_version,
      "state" => state
    }
  end

  defp occurrence_payload(state, source_evidence) do
    run_at = state["scheduled_at"]
    {:ok, scheduled_at, 0} = DateTime.from_iso8601(run_at)
    run_date = DateTime.to_date(scheduled_at)
    locator = state["source_locator"]

    metadata =
      state["payload"]
      |> Map.get("metadata", %{})
      |> stringify_keys()
      |> Map.merge(%{
        @evidence_key => source_evidence,
        "recurring_occurrence" => state["occurrence_count"] + 1,
        "recurring_run_at" => run_at,
        "recurring_template_id" => state["template_id"]
      })

    state["payload"]
    |> Map.put("source_system", locator["source_system"])
    |> Map.put("source_id", locator["source_id"])
    |> Map.put("bill_id", locator["source_id"])
    |> Map.put("bill_date", run_date)
    |> Map.put("document_date", run_date)
    |> Map.put("effective_date", run_date)
    |> Map.put("metadata", metadata)
    |> put_mode_status(state["mode"])
  end

  defp put_mode_status(payload, "reminder") do
    payload
    |> Map.put("status", "draft")
    |> Map.put("approval_status", "draft")
  end

  defp put_mode_status(payload, _mode), do: payload

  defp payload_evidence(payload) when is_map(payload) do
    payload
    |> Map.get("metadata", %{})
    |> Map.get(@evidence_key)
  end

  defp payload_evidence(_payload), do: nil

  defp payload_authority_projection(payload) when is_map(payload) do
    %{
      "bill_date" => normalized_date(Map.get(payload, "bill_date")),
      "currency" => Map.get(payload, "currency"),
      "document_date" => normalized_date(Map.get(payload, "document_date")),
      "effective_date" => normalized_date(Map.get(payload, "effective_date")),
      "lines" =>
        payload
        |> Map.get("lines", [])
        |> Enum.map(fn line ->
          %{
            "account_id" => Map.get(line, "account_id"),
            "amount" => normalized_decimal(Map.get(line, "amount")),
            "line_key" =>
              InvoiceLineIdentity.stable_key(
                Map.get(line, "line_key"),
                Map.get(line, "line_ref")
              )
          }
        end)
        |> Enum.sort_by(& &1["line_key"]),
      "total_amount" => normalized_decimal(Map.get(payload, "total_amount")),
      "vendor_id" => Map.get(payload, "vendor_id")
    }
  end

  defp normalized_decimal(value) do
    case Decimal.cast(value) do
      {:ok, decimal} -> decimal |> Decimal.normalize() |> Decimal.to_string(:normal)
      :error -> value
    end
  end

  defp normalized_date(%Date{} = value), do: Date.to_iso8601(value)
  defp normalized_date(value), do: value

  defp event_key(identity),
    do:
      "recurring-vendor-bill:#{identity.template_id}:#{canonical_datetime(identity.scheduled_at)}"

  defp same_datetime?(%DateTime{} = left, %DateTime{} = right),
    do: DateTime.compare(left, right) == :eq

  defp same_datetime?(_left, _right), do: false

  defp canonical_datetime(%DateTime{} = datetime),
    do: DateTime.to_iso8601(datetime)

  defp datetime_string(nil), do: nil
  defp datetime_string(%DateTime{} = datetime), do: canonical_datetime(datetime)
  defp date_string(nil), do: nil
  defp date_string(%Date{} = date), do: Date.to_iso8601(date)
  defp atom_string(nil), do: nil
  defp atom_string(value) when is_atom(value), do: Atom.to_string(value)
  defp atom_string(value) when is_binary(value), do: value

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {to_string(key), stringify_keys(value)} end)
  end

  defp stringify_keys(list) when is_list(list), do: Enum.map(list, &stringify_keys/1)
  defp stringify_keys(value), do: value

  defp evidence_locator(template_id, scheduled_at) do
    source_locator(template_id, scheduled_at)
  end

  defp normalized_uuid?(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid == value
      :error -> false
    end
  end

  defp valid_datetime?(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, 0} -> DateTime.to_iso8601(datetime) == value
      _invalid -> false
    end
  end

  defp valid_datetime?(_value), do: false

  defp valid_optional_datetime?(nil), do: true
  defp valid_optional_datetime?(value), do: valid_datetime?(value)

  defp valid_optional_date?(nil), do: true

  defp valid_optional_date?(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> Date.to_iso8601(date) == value
      {:error, _reason} -> false
    end
  end

  defp valid_optional_date?(_value), do: false
end
