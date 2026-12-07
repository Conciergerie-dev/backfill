# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.FxRevaluationOccurrence do
  @moduledoc """
  Builds and verifies one authenticated manual FX posting occurrence.

  The occurrence binds the operator command to exact tenant configuration,
  period state, source journal rows, account UUIDs, exchange-rate records,
  policy inputs, generated entry templates, and reversal schedule. Mutable CLI
  strings never select actor identity or causation.
  """

  alias Backfill.Domains.{Finance, Ledger}
  alias Backfill.Finance.{FxExposures, FxRevaluation, FxRevaluationOperator}
  alias Backfill.LedgerCI.{CanonicalJSON, ExecutionManifests}
  alias Backfill.Policies.{Config, Execution, Registry}
  alias Backfill.Provenance.Digest
  alias Backfill.Resources.Finance.{ExchangeRate, FxRevaluationRun}

  require Ash.Query

  @schema_version 1
  @policy_version 1
  @executor_id "Backfill.Finance.FxRevaluation/manual-post"
  @reversal_time "00:05:00Z"

  @entry_fields [
    :entry_date,
    :document_date,
    :effective_date,
    :rate_date,
    :rate_provenance,
    :memo,
    :status
  ]

  @line_fields [
    :account_id,
    :debit_amount,
    :credit_amount,
    :transaction_currency,
    :transaction_debit_amount,
    :transaction_credit_amount,
    :functional_currency,
    :functional_debit_amount,
    :functional_credit_amount,
    :exchange_rate,
    :exchange_rate_date,
    :exchange_rate_source,
    :exchange_rate_metadata,
    :valuation_basis,
    :source_version_id,
    :source_line_id,
    :dimensions,
    :metadata,
    :memo,
    :line_number
  ]

  @doc "Builds the exact immutable authority and posting plan for one command."
  @spec prepare(map(), map(), FxRevaluationOperator.t(), String.t(), keyword()) ::
          {:ok, %{request_attrs: map(), items: [map()]}} | {:error, map()}
  def prepare(tenant, preview, %FxRevaluationOperator{} = operator, command_key, opts)
      when is_map(preview) and is_binary(command_key) and is_list(opts) do
    with true <- tenant.id == operator.tenant_id,
         true <- preview.tenant_id == tenant.id,
         {_, command_key_digest} <- Digest.idempotency("fx-revaluation:manual-post", command_key),
         request_id <-
           deterministic_uuid("#{tenant.id}:#{operator.api_client_id}:#{command_key_digest}"),
         command <- command_state(tenant.id, preview.period_end, command_key_digest, opts),
         command_digest <- Digest.component("fx-revaluation-command", command),
         {:ok, items} <- build_items(tenant, preview, request_id),
         reversal_schedule <- reversal_schedule(preview.period_end),
         generated_entries <- Enum.map(items, & &1.generated_entry),
         generated_entries_digest <-
           Digest.component("fx-revaluation-generated-entries", generated_entries),
         config_state <- config_state(tenant, items, reversal_schedule),
         config_digest <- Digest.component("fx-revaluation-config", config_state),
         release_digest <- Keyword.get(opts, :release_digest, release_digest()),
         source_evidence <-
           source_evidence(%{
             tenant: tenant,
             preview: preview,
             operator: operator,
             command: command,
             command_digest: command_digest,
             config_state: config_state,
             config_digest: config_digest,
             release_digest: release_digest,
             items: items,
             generated_entries_digest: generated_entries_digest,
             reversal_schedule: reversal_schedule
           }),
         authority_digest <- Digest.component("fx-revaluation-authority", source_evidence) do
      requested_at = Keyword.get(opts, :accepted_at, DateTime.utc_now())

      {:ok,
       %{
         request_attrs: %{
           id: request_id,
           tenant_id: tenant.id,
           api_client_id: operator.api_client_id,
           api_client_name: operator.api_client_name,
           api_client_scopes: operator.scopes,
           period_end: preview.period_end,
           reversal_date: Date.add(preview.period_end, 1),
           command_key_digest: command_key_digest,
           command_digest: command_digest,
           config_digest: config_digest,
           release_digest: release_digest,
           authority_digest: authority_digest,
           generated_entries_digest: generated_entries_digest,
           reversal_schedule_digest: reversal_schedule["digest"],
           source_evidence: source_evidence,
           requested_at: requested_at,
           approved_at: requested_at
         },
         items: items
       }}
    else
      false -> {:error, %{type: :fx_revaluation_authority_tenant_mismatch}}
      {:error, _reason} = error -> error
    end
  rescue
    error in ArgumentError ->
      {:error, %{type: :fx_revaluation_authority_invalid, reason: Exception.message(error)}}
  end

  def prepare(_tenant, _preview, _operator, _command_key, _opts),
    do: {:error, %{type: :fx_revaluation_operator_required}}

  @doc "Returns the fields that must remain immutable on an accepted request retry."
  @spec request_identity_fields() :: [atom()]
  def request_identity_fields do
    [
      :tenant_id,
      :api_client_id,
      :api_client_name,
      :api_client_scopes,
      :period_end,
      :reversal_date,
      :command_key_digest,
      :command_digest,
      :config_digest,
      :release_digest,
      :authority_digest,
      :generated_entries_digest,
      :reversal_schedule_digest,
      :source_evidence
    ]
  end

  @doc "Returns the stable ID for an exposure run across releases and retries."
  @spec run_id(Ecto.UUID.t(), map()) :: Ecto.UUID.t()
  def run_id(tenant_id, exposure) do
    deterministic_uuid(
      Enum.join(
        [
          tenant_id,
          Date.to_iso8601(exposure.period_end),
          exposure.account_id,
          exposure.exposure_reference,
          exposure.transaction_currency,
          @policy_version
        ],
        ":"
      )
    )
  end

  @doc "Returns a stable exposure occurrence key."
  @spec occurrence_key(Ecto.UUID.t(), map()) :: String.t()
  def occurrence_key(tenant_id, exposure) do
    Digest.component("fx-revaluation-exposure-occurrence", %{
      tenant_id: tenant_id,
      period_end: exposure.period_end,
      account_id: exposure.account_id,
      exposure_reference: exposure.exposure_reference,
      transaction_currency: exposure.transaction_currency,
      policy_version: @policy_version
    })
  end

  @doc "Normalizes the exact policy-created journal entry for evidence comparison."
  @spec generated_entry_state(map(), [map()], Ecto.UUID.t()) :: map()
  def generated_entry_state(entry, lines, version_id) do
    normalized_lines =
      lines
      |> Enum.map(fn line ->
        @line_fields
        |> Map.new(fn
          :metadata -> {:metadata, normalize_amount_metadata(Map.get(line, :metadata))}
          field -> {field, Map.get(line, field)}
        end)
        |> Map.update(:source_version_id, nil, fn
          ^version_id -> "$version"
          other -> other
        end)
      end)
      |> Enum.sort_by(&Map.get(&1, :line_number))

    json_safe(%{
      entry: Map.new(@entry_fields, &{&1, Map.get(entry, &1)}),
      lines: normalized_lines
    })
  end

  @doc "Builds the immutable causal evidence carried by a reversal job."
  @spec reversal_evidence(map(), map(), map(), Date.t()) :: map()
  def reversal_evidence(request, run, original_entry_state, %Date{} = reversal_date) do
    state = %{
      "schema_version" => @schema_version,
      "kind" => "fx_revaluation_scheduled_reversal",
      "tenant_id" => request.tenant_id,
      "request_id" => request.id,
      "request_authority_digest" => request.authority_digest,
      "run_id" => run.id,
      "occurrence_key" => run.occurrence_key,
      "run_authority_digest" => run.authority_digest,
      "journal_entry_id" => run.journal_entry_id,
      "generated_entry_digest" => run.generated_entry_digest,
      "original_entry_digest" =>
        Digest.component("fx-revaluation-original-entry", original_entry_state),
      "reversal_date" => Date.to_iso8601(reversal_date),
      "reversal_schedule_digest" => request.reversal_schedule_digest
    }

    Map.put(state, "digest", Digest.component("fx-revaluation-reversal", state))
  end

  @doc "Returns the release identity recorded for a newly accepted command."
  @spec release_digest() :: String.t()
  def release_digest do
    System.get_env("BACKFILL_RELEASE_DIGEST") ||
      Application.get_env(:backfill_core, :release_digest) ||
      "backfill_core:" <> to_string(Application.spec(:backfill_core, :vsn) || "unknown")
  end

  defp build_items(tenant, preview, request_id) do
    preview.resolved
    |> Enum.reject(&Decimal.equal?(&1.adjustment_amount, 0))
    |> Enum.sort_by(&{&1.account_id, &1.exposure_reference, &1.transaction_currency})
    |> Enum.reduce_while({:ok, []}, fn exposure, {:ok, items} ->
      case build_item(tenant, exposure, request_id) do
        {:ok, item} -> {:cont, {:ok, [item | items]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      {:error, _reason} = error -> error
    end
  end

  defp build_item(tenant, exposure, request_id) do
    occurrence_key = occurrence_key(tenant.id, exposure)

    with {:ok, run_id} <- existing_or_deterministic_run_id(tenant.id, exposure, request_id),
         fake_version_id <- deterministic_uuid("#{occurrence_key}:version"),
         payload <- payload(exposure, run_id),
         {:ok, account} <-
           Ledger.get_canonical_account(exposure.account_id,
             authorize?: false,
             tenant: tenant.id
           ),
         true <- account.tenant_id == tenant.id,
         source_rows <- FxExposures.source_rows(tenant.id, exposure.period_end, exposure),
         true <- source_rows != [],
         {:ok, rate_records} <- rate_records(tenant.id, exposure.closing_rate_metadata),
         fake_version <- %{
           id: fake_version_id,
           document_id: run_id,
           document_type: "fx_revaluation",
           tenant_id: tenant.id,
           currency: exposure.transaction_currency,
           total_amount: Decimal.abs(exposure.adjustment_amount),
           document_date: exposure.period_end,
           effective_date: exposure.period_end,
           recorded_at: DateTime.new!(exposure.period_end, ~T[00:00:00], "Etc/UTC"),
           payload: payload
         },
         {:ok, policy_meta} <- policy_meta(fake_version),
         posting_mode <- Config.get_posting_mode(policy_meta, tenant, "fx_revaluation"),
         resolution <- ExecutionManifests.resolve(fake_version, policy_meta, tenant, posting_mode),
         {:ok, generated} <-
           Execution.run(
             policy_meta.module,
             fake_version,
             tenant,
             posting_mode,
             resolution.execution_config
           ),
         generated_entry <-
           expected_entry_state(generated, fake_version_id, posting_mode),
         generated_entry_digest <-
           Digest.component("fx-revaluation-generated-entry", generated_entry) do
      source_evidence =
        json_safe(%{
          account:
            Map.take(account, [
              :id,
              :tenant_id,
              :source_system,
              :source_id,
              :type,
              :active,
              :slot,
              :updated_at
            ]),
          exposure:
            Map.take(exposure, [
              :account_id,
              :exposure_reference,
              :exposure_type,
              :transaction_currency,
              :functional_currency,
              :native_balance,
              :functional_carrying_amount,
              :remeasured_functional_amount,
              :adjustment_amount,
              :closing_rate,
              :closing_rate_date,
              :closing_rate_source,
              :closing_rate_metadata,
              :period_end
            ]),
          source_rows: source_rows,
          rate_records: rate_records,
          policy_inputs: resolution.components
        })

      {:ok,
       %{
         exposure: exposure,
         run_id: run_id,
         occurrence_key: occurrence_key,
         payload: payload,
         source_evidence: source_evidence,
         authority_digest: Digest.component("fx-revaluation-exposure-authority", source_evidence),
         generated_entry: generated_entry,
         generated_entry_digest: generated_entry_digest,
         posting_mode: posting_mode
       }}
    else
      false ->
        {:error, %{type: :fx_revaluation_source_authority_invalid}}

      {:error, reason} ->
        {:error, %{type: :fx_revaluation_source_authority_invalid, reason: reason}}
    end
  end

  defp existing_or_deterministic_run_id(tenant_id, exposure, request_id) do
    case Ledger.list_fx_revaluation_runs!(
           query: existing_run_query(tenant_id, exposure),
           authorize?: false,
           tenant: tenant_id
         ) do
      [] ->
        {:ok, run_id(tenant_id, exposure)}

      [%{request_id: ^request_id} = run] ->
        {:ok, run.id}

      [%{request_id: nil, status: status} = run] when status in [:previewed, :blocked] ->
        {:ok, run.id}

      [run] ->
        {:error,
         %{
           type: :fx_revaluation_existing_occurrence_conflict,
           run_id: run.id,
           status: run.status
         }}

      _multiple ->
        {:error, %{type: :fx_revaluation_duplicate_occurrence_runs}}
    end
  end

  defp existing_run_query(tenant_id, exposure) do
    FxRevaluationRun
    |> Ash.Query.filter(
      tenant_id == ^tenant_id and period_end == ^exposure.period_end and
        account_id == ^exposure.account_id and
        exposure_reference == ^exposure.exposure_reference and
        transaction_currency == ^exposure.transaction_currency and
        policy_version == @policy_version
    )
  end

  defp rate_records(tenant_id, metadata) do
    ids = Map.get(metadata, :rate_record_ids) || Map.get(metadata, "rate_record_ids") || []

    records =
      if ids == [] do
        []
      else
        query = Ash.Query.filter(ExchangeRate, id in ^ids)

        Finance.list_exchange_rates!(
          query: query,
          authorize?: false,
          tenant: tenant_id
        )
        |> Enum.sort_by(& &1.id)
      end

    if Enum.sort(Enum.map(records, & &1.id)) == Enum.sort(ids) do
      {:ok,
       Enum.map(records, fn record ->
         Map.take(record, [
           :id,
           :tenant_id,
           :rate_date,
           :from_currency,
           :to_currency,
           :rate,
           :rate_type,
           :source,
           :source_reference,
           :observed_at,
           :metadata,
           :active,
           :supersedes_rate_id,
           :updated_at
         ])
       end)}
    else
      {:error, :fx_revaluation_rate_record_missing}
    end
  end

  defp policy_meta(fake_version) do
    policies =
      fake_version
      |> Registry.list_applicable_to_document()
      |> Registry.resolve_conflicts(fake_version)

    case policies do
      [%{module: Backfill.Policies.FxRevaluationPack} = policy] -> {:ok, policy}
      _other -> {:error, :fx_revaluation_policy_selection_changed}
    end
  end

  defp expected_entry_state(%{entry: entry, lines: lines}, version_id, posting_mode) do
    status = if posting_mode == :auto_post, do: :posted, else: :draft
    generated_entry_state(Map.put(entry, :status, status), lines, version_id)
  end

  defp command_state(tenant_id, period_end, command_key_digest, opts) do
    Keyword.get(opts, :command, %{
      "task" => "mix backfill.fx.revaluation",
      "arguments" => %{
        "tenant" => tenant_id,
        "period_end" => Date.to_iso8601(period_end),
        "post" => true
      },
      "command_key_digest" => command_key_digest,
      "schema_version" => @schema_version
    })
    |> json_safe()
  end

  defp config_state(tenant, items, reversal_schedule) do
    json_safe(%{
      executor_id: @executor_id,
      policy_version: @policy_version,
      tenant:
        Map.take(tenant, [
          :id,
          :functional_currency,
          :currency_capability,
          :posting_mode,
          :approval_settings,
          :books_closed_through,
          :closing_date_enforcement,
          :timezone,
          :updated_at
        ]),
      policy_inputs: Enum.map(items, & &1.source_evidence["policy_inputs"]),
      reversal_schedule: reversal_schedule
    })
  end

  defp source_evidence(context) do
    tenant = context.tenant
    preview = context.preview
    operator = context.operator
    items = context.items

    json_safe(%{
      schema_version: @schema_version,
      kind: "fx_revaluation_operator_request",
      tenant_id: tenant.id,
      period_end: preview.period_end,
      functional_currency: preview.functional_currency,
      operator: %{
        api_client_id: operator.api_client_id,
        api_client_name: operator.api_client_name,
        scopes: operator.scopes
      },
      command: context.command,
      command_digest: context.command_digest,
      config: context.config_state,
      config_digest: context.config_digest,
      release_digest: context.release_digest,
      unresolved: preview.unresolved,
      items:
        Enum.map(items, fn item ->
          %{
            occurrence_key: item.occurrence_key,
            run_id: item.run_id,
            authority_digest: item.authority_digest,
            source_evidence: item.source_evidence,
            generated_entry: item.generated_entry,
            generated_entry_digest: item.generated_entry_digest
          }
        end),
      generated_entries_digest: context.generated_entries_digest,
      reversal_schedule: context.reversal_schedule
    })
  end

  defp reversal_schedule(period_end) do
    state = %{
      "worker" => FxRevaluation.reversal_worker_name(),
      "reversal_date" => period_end |> Date.add(1) |> Date.to_iso8601(),
      "scheduled_time" => @reversal_time,
      "timezone" => "Etc/UTC"
    }

    Map.put(state, "digest", Digest.component("fx-revaluation-reversal-schedule", state))
  end

  defp payload(exposure, run_id) do
    %{
      "run_id" => run_id,
      "period_end" => Date.to_iso8601(exposure.period_end),
      "account_id" => exposure.account_id,
      "exposure_reference" => exposure.exposure_reference,
      "exposure_type" => Atom.to_string(exposure.exposure_type),
      "transaction_currency" => exposure.transaction_currency,
      "functional_currency" => exposure.functional_currency,
      "native_balance" => Decimal.to_string(exposure.native_balance),
      "functional_carrying_amount" => Decimal.to_string(exposure.functional_carrying_amount),
      "remeasured_functional_amount" => Decimal.to_string(exposure.remeasured_functional_amount),
      "adjustment_amount" => Decimal.to_string(exposure.adjustment_amount),
      "closing_rate" => Decimal.to_string(exposure.closing_rate),
      "closing_rate_date" => Date.to_iso8601(exposure.closing_rate_date),
      "closing_rate_source" => exposure.closing_rate_source,
      "closing_rate_metadata" => json_safe(exposure.closing_rate_metadata),
      "policy_version" => @policy_version
    }
  end

  defp deterministic_uuid(value) do
    <<part1::binary-size(8), part2::binary-size(4), _version::binary-size(1),
      part3::binary-size(3), _variant::binary-size(1), part4::binary-size(3),
      part5::binary-size(12), _rest::binary>> =
      value
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)

    "#{part1}-#{part2}-5#{part3}-8#{part4}-#{part5}"
  end

  defp normalize_amount_metadata(%_{} = value), do: value

  defp normalize_amount_metadata(value) when is_map(value) do
    Map.new(value, &normalize_metadata_pair/1)
  end

  defp normalize_amount_metadata(value) when is_list(value),
    do: Enum.map(value, &normalize_amount_metadata/1)

  defp normalize_amount_metadata(value), do: value

  defp normalize_metadata_pair({key, nested}) do
    if key |> to_string() |> String.ends_with?("_amount") do
      normalize_amount_pair(key, nested)
    else
      {key, normalize_amount_metadata(nested)}
    end
  end

  defp normalize_amount_pair(key, nested) do
    case Decimal.cast(nested) do
      {:ok, decimal} -> {key, decimal |> Decimal.normalize() |> Decimal.to_string(:normal)}
      :error -> {key, normalize_amount_metadata(nested)}
    end
  end

  defp json_safe(value) do
    value
    |> CanonicalJSON.encode!()
    |> Jason.decode!()
  end
end
