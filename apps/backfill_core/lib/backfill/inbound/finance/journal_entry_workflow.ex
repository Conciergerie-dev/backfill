# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.JournalEntryWorkflow do
  @moduledoc """
  Shared canonical validation and persistence boundary for journal entries.
  """

  import Ecto.Query

  alias Backfill.Canonical.JournalEntry
  alias Backfill.Contracts.Canonical.JournalEntry, as: JournalEntryContract
  alias Backfill.Contracts.Validator
  alias Backfill.Domains.Platform
  alias Backfill.Inbound.Payloads.JournalEntry, as: JournalEntryPayload
  alias Backfill.Ledger.PeriodLock
  alias Backfill.MapUtils
  alias Backfill.Policies.CurrencyValuation

  alias Backfill.Provenance.{
    Digest,
    ManualJournalCommandIdentity,
    MutationContext,
    MutationEventContext,
    ResourcePropagation
  }

  alias Backfill.Provenance.Adapters.ManualJournalEntry, as: ManualJournalAdapter
  alias Backfill.Provenance.Codecs.ManualJournalEntry, as: ManualJournalCodec
  alias Backfill.Provenance.Specs.ManualJournalEntry, as: ManualJournalSpec
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, LedgerMutationGroup}
  alias Backfill.Resources.Finance.Lookups
  alias Backfill.Tenants

  @param_atom_keys %{
    "source_id" => :source_id,
    "source_system" => :source_system,
    "connection_id" => :connection_id,
    "entry_number" => :entry_number,
    "entry_date" => :entry_date,
    "document_date" => :document_date,
    "effective_date" => :effective_date,
    "posting_period" => :posting_period,
    "approval_status" => :approval_status,
    "memo" => :memo,
    "currency" => :currency,
    "functional_currency" => :functional_currency,
    "primary_transaction_currency" => :primary_transaction_currency,
    "rate_date" => :rate_date,
    "rate_provenance" => :rate_provenance,
    "currency_schema_version" => :currency_schema_version,
    "currency_conversion_status" => :currency_conversion_status,
    "dimensions" => :dimensions,
    "metadata" => :metadata,
    "lines" => :lines
  }

  @doc """
  Validates a journal entry payload and returns the canonical/resource shapes.
  """
  def validate(params) when is_map(params) do
    with {:ok, payload} <- JournalEntryPayload.validate(params),
         canonical = JournalEntry.from_payload(payload),
         canonical_map = JournalEntry.to_map(canonical),
         :ok <- Validator.validate(JournalEntryContract, canonical_map) do
      {:ok,
       %{
         payload: payload,
         canonical: canonical,
         canonical_map: canonical_map
       }}
    else
      {:error, {:invalid_payload, _errors}} = error -> error
      {:error, errors} when is_map(errors) -> {:error, {:invalid_contract, errors}}
    end
  end

  def validate(_params), do: {:error, {:invalid_payload, %{payload: ["must be a valid map"]}}}

  @doc """
  Creates a `Finance.JournalEntry` from a validated canonical payload.
  """
  def create(tenant, params, opts \\ [])

  def create(%{id: tenant_id}, params, opts), do: create(tenant_id, params, opts)

  def create(tenant_id, params, opts) when is_binary(tenant_id) do
    with {:ok, provenance} <- actor_provenance(opts, :create),
         {:ok, actor} <- actor(opts, tenant_id),
         params <- create_identity(params, tenant_id, provenance),
         {:ok, %{canonical: canonical}} <- validate(params),
         {:ok, canonical} <- resolve_line_segments(canonical, tenant_id),
         {:ok, attrs} <- valued_resource_attrs(canonical, tenant_id),
         payload <- resource_attrs_payload(attrs),
         {:ok, tenant} <- tenant(tenant_id) do
      run_actor_command(tenant, actor, provenance, payload, canonical, nil, opts)
    end
  end

  @doc """
  Creates a manual JournalEntry for a trusted internal system occurrence.

  This is deliberately separate from `create/3`: user-facing commands must keep
  supplying an authenticated actor and actor provenance. Internal callers must
  provide the complete, server-constructed system context/event pair.
  """
  def create_system(tenant, params, opts \\ [])

  def create_system(%{id: tenant_id}, params, opts), do: create_system(tenant_id, params, opts)

  def create_system(tenant_id, params, opts) when is_binary(tenant_id) do
    with {:ok, mutation_context, mutation_event} <- system_provenance(opts, tenant_id),
         params <- create_identity(params, tenant_id, mutation_context),
         {:ok, %{canonical: canonical}} <- validate(params),
         {:ok, canonical} <- resolve_line_segments(canonical, tenant_id),
         {:ok, attrs} <- valued_resource_attrs(canonical, tenant_id),
         payload <- resource_attrs_payload(attrs),
         {:ok, tenant} <- tenant(tenant_id) do
      run_system_command(tenant, canonical, payload, mutation_context, mutation_event, opts)
    end
  end

  @doc """
  Updates a draft `Finance.JournalEntry` through the canonical validation path.
  """
  def update_draft(entry, params, opts \\ []) when is_map(params) do
    tenant_id = Keyword.get(opts, :tenant) || entry.tenant_id

    with {:ok, provenance} <- actor_provenance(opts, :update_draft),
         {:ok, actor} <- actor(opts, tenant_id),
         :ok <- target_matches(provenance, entry),
         :ok <- ensure_reverses_entry_id_unchanged(entry, params),
         {:ok, loaded_entry} <- Ash.load(entry, [:lines], tenant: tenant_id, actor: actor),
         {:ok, %{canonical: canonical}} <- validate(payload_from_entry(loaded_entry, params)),
         {:ok, canonical} <- resolve_line_segments(canonical, tenant_id),
         {:ok, valued_attrs} <- valued_resource_attrs(canonical, tenant_id),
         payload <- resource_attrs_payload(valued_attrs),
         {:ok, tenant} <- tenant(tenant_id) do
      run_actor_command(tenant, actor, provenance, payload, canonical, entry, opts)
    end
  end

  def post(entry, opts \\ []) do
    run_semantic(entry, :post, %{}, opts)
  end

  def update_memo(entry, memo, opts \\ []) do
    run_semantic(entry, :update_memo, %{"memo" => memo}, opts)
  end

  def delete_draft(entry, opts \\ []) do
    case run_semantic(entry, :delete_draft, %{}, opts) do
      {:ok, _entry} -> :ok
      {:error, _reason} = error -> error
    end
  end

  @doc "Atomically creates and links a reversal as effects of one authenticated root command."
  def reverse(entry, opts \\ []) do
    tenant_id = Keyword.get(opts, :tenant) || entry.tenant_id

    with {:ok, provenance} <- actor_provenance(opts, :reverse),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         :ok <- target_matches(provenance, entry) do
      requested_date = Keyword.get(opts, :entry_date, Date.utc_today())
      effective_date = PeriodLock.first_open_date(tenant_id, requested_date)

      reversal = %{
        "schema_version" => 1,
        "original_entry_id" => entry.id,
        "reversal_entry_id" =>
          ManualJournalCommandIdentity.reversal_entry_id(tenant_id, entry.id, command_key),
        "reversal_source_id" =>
          ManualJournalCommandIdentity.reversal_source_id(
            entry.source_id || "journal-entry:#{entry.id}",
            command_key
          ),
        "requested_entry_date" => Date.to_iso8601(requested_date),
        "effective_entry_date" => Date.to_iso8601(effective_date),
        "closed_through" =>
          case PeriodLock.closed_through(tenant_id) do
            %Date{} = date -> Date.to_iso8601(date)
            nil -> nil
          end,
        "command_digest" =>
          ManualJournalCommandIdentity.command_digest(
            tenant_id,
            :reverse,
            command_key,
            entry.id
          )
      }

      run_semantic(entry, :reverse, %{"manual_reversal" => reversal}, opts)
    else
      :error -> {:error, :manual_journal_actor_provenance_required}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Maps a canonical journal entry to the persistent ledger resource attrs.
  """
  def to_resource_attrs(%JournalEntry{} = canonical, tenant_id) do
    posted_at =
      if canonical.status in ["posted", :posted] do
        entry_date = canonical.effective_date || canonical.entry_date
        if entry_date, do: DateTime.new!(entry_date, ~T[00:00:00], "Etc/UTC")
      end

    %{}
    |> MapUtils.maybe_put(:tenant_id, tenant_id)
    |> MapUtils.maybe_put(:source_id, canonical.source_id)
    |> MapUtils.maybe_put(:source_system, canonical.source_system)
    |> MapUtils.maybe_put(:connection_id, canonical.connection_id)
    |> MapUtils.maybe_put(:entry_date, canonical.effective_date || canonical.entry_date)
    |> MapUtils.maybe_put(:entry_number, canonical.entry_number)
    |> MapUtils.maybe_put(:document_date, canonical.document_date || canonical.entry_date)
    |> MapUtils.maybe_put(:effective_date, canonical.effective_date || canonical.entry_date)
    |> MapUtils.maybe_put(:posting_period, canonical.posting_period)
    |> MapUtils.maybe_put(:status, canonical.status)
    |> MapUtils.maybe_put(:approval_status, canonical.approval_status)
    |> MapUtils.maybe_put(:posted_at, posted_at)
    |> MapUtils.maybe_put(:memo, canonical.memo)
    |> MapUtils.maybe_put(:reverses_entry_id, canonical.reverses_entry_id)
    |> MapUtils.maybe_put(:currency, canonical.currency)
    |> MapUtils.maybe_put(:functional_currency, canonical.functional_currency)
    |> MapUtils.maybe_put(:primary_transaction_currency, canonical.primary_transaction_currency)
    |> MapUtils.maybe_put(:rate_date, canonical.rate_date)
    |> MapUtils.maybe_put(:rate_provenance, canonical.rate_provenance)
    |> MapUtils.maybe_put(:currency_schema_version, canonical.currency_schema_version)
    |> MapUtils.maybe_put(:currency_conversion_status, canonical.currency_conversion_status)
    |> MapUtils.maybe_put(:dimensions, canonical.dimensions || %{})
    |> MapUtils.maybe_put(:metadata, canonical.metadata || %{})
    |> Map.put(:lines, resource_lines(canonical.lines, tenant_id))
  end

  defp resource_lines(lines, tenant_id) do
    lines
    |> Enum.with_index(1)
    |> Enum.map(fn {line, index} ->
      line =
        case line do
          %{__struct__: _} -> Map.from_struct(line)
          _ -> line
        end

      %{}
      |> MapUtils.maybe_put(:tenant_id, tenant_id)
      |> MapUtils.maybe_put(:line_number, line_value(line, :line_number) || index)
      |> MapUtils.maybe_put(:source_line_id, line_value(line, :line_ref))
      |> MapUtils.maybe_put(:account_id, line_value(line, :account_id))
      |> MapUtils.maybe_put(:account_code, line_value(line, :account_code))
      |> MapUtils.maybe_put(:debit_amount, line_value(line, :debit_amount))
      |> MapUtils.maybe_put(:credit_amount, line_value(line, :credit_amount))
      |> MapUtils.maybe_put(:transaction_currency, line_value(line, :transaction_currency))
      |> MapUtils.maybe_put(
        :transaction_debit_amount,
        line_value(line, :transaction_debit_amount)
      )
      |> MapUtils.maybe_put(
        :transaction_credit_amount,
        line_value(line, :transaction_credit_amount)
      )
      |> MapUtils.maybe_put(:functional_currency, line_value(line, :functional_currency))
      |> MapUtils.maybe_put(:functional_debit_amount, line_value(line, :functional_debit_amount))
      |> MapUtils.maybe_put(
        :functional_credit_amount,
        line_value(line, :functional_credit_amount)
      )
      |> MapUtils.maybe_put(:exchange_rate, line_value(line, :exchange_rate))
      |> MapUtils.maybe_put(:exchange_rate_date, line_value(line, :exchange_rate_date))
      |> MapUtils.maybe_put(:exchange_rate_source, line_value(line, :exchange_rate_source))
      |> MapUtils.maybe_put(:exchange_rate_metadata, line_value(line, :exchange_rate_metadata))
      |> MapUtils.maybe_put(:valuation_basis, line_value(line, :valuation_basis))
      |> MapUtils.maybe_put(:class_id, line_value(line, :class_id))
      |> MapUtils.maybe_put(:location_id, line_value(line, :location_id))
      |> MapUtils.maybe_put(:dimensions, line_value(line, :dimensions) || %{})
      |> MapUtils.maybe_put(:metadata, line_value(line, :metadata) || %{})
      |> MapUtils.maybe_put(:memo, line_value(line, :description))
    end)
  end

  defp resolve_line_segments(canonical, tenant_id) do
    case Lookups.resolve_line_segments(tenant_id, canonical.lines) do
      {:ok, lines} -> {:ok, %{canonical | lines: lines}}
      {:error, reason} -> {:error, {:invalid_payload, %{lines: [inspect(reason)]}}}
    end
  end

  defp valued_resource_attrs(canonical, tenant_id) do
    tenant = Platform.get_tenant!(tenant_id, authorize?: false, tenant: tenant_id)

    transaction_currency =
      canonical.primary_transaction_currency || canonical.currency || tenant.functional_currency

    canonical = %{
      canonical
      | currency: transaction_currency,
        primary_transaction_currency: transaction_currency
    }

    attrs = to_resource_attrs(canonical, tenant_id)
    {lines, entry_attrs} = Map.pop!(attrs, :lines)

    lines =
      Enum.map(lines, fn line ->
        line
        |> Map.drop([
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
          :valuation_basis
        ])
        |> Map.put(:valuation_basis, :current)
      end)

    canonical_version = %{
      currency: transaction_currency,
      effective_date: canonical.effective_date || canonical.entry_date,
      document_date: canonical.document_date || canonical.entry_date
    }

    case CurrencyValuation.value(tenant, canonical_version, entry_attrs, lines) do
      {:ok, %{entry: entry, lines: valued_lines}} ->
        {:ok, Map.put(entry, :lines, valued_lines)}

      {:error, error} ->
        {:error, {:invalid_payload, %{currency: [currency_error_message(error)]}}}
    end
  end

  defp currency_error_message(%{type: :foreign_posting_disabled}) do
    "foreign-currency journal posting is not enabled for this tenant"
  end

  defp currency_error_message(%{type: :rate_unavailable, rate_date: rate_date}) do
    "no eligible exchange rate is available for #{rate_date}"
  end

  defp currency_error_message(%{type: type}), do: "currency valuation failed: #{type}"

  defp run_semantic(entry, action, changes, opts) do
    tenant_id = Keyword.get(opts, :tenant) || entry.tenant_id

    with {:ok, provenance} <- actor_provenance(opts, action),
         {:ok, actor} <- actor(opts, tenant_id),
         :ok <- target_matches(provenance, entry),
         {:ok, tenant} <- tenant(tenant_id) do
      Repo.transaction(fn ->
        Repo.put_tenant(to_string(tenant_id))

        # Baseline authentication and root persistence intentionally share this transaction.
        # credo:disable-for-next-line Credo.Check.Refactor.Nesting
        with {:ok, %{document: target}} <-
               ManualJournalAdapter.bootstrap_head(tenant, entry, actor: actor),
             payload <- semantic_payload(target, action, changes, provenance),
             {:ok, %{canonical: canonical}} <- validate(payload),
             {:ok, document} <-
               run_actor_command_in_transaction(
                 tenant,
                 actor,
                 provenance,
                 payload,
                 canonical,
                 target,
                 action,
                 opts
               ) do
          document
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
      |> case do
        {:ok, document} -> {:ok, document}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp run_actor_command(tenant, actor, provenance, payload, canonical, target, opts) do
    Repo.transaction(fn ->
      Repo.put_tenant(to_string(tenant.id))

      with {:ok, target} <- bootstrap_target(tenant, target, actor),
           {:ok, document} <-
             run_actor_command_in_transaction(
               tenant,
               actor,
               provenance,
               payload,
               canonical,
               target,
               semantic_action(Keyword.fetch!(provenance, :action)),
               opts
             ) do
        document
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, document} -> {:ok, document}
      {:error, reason} -> {:error, reason}
    end
  end

  defp run_system_command(tenant, canonical, payload, mutation_context, mutation_event, opts) do
    Repo.transaction(fn ->
      Repo.put_tenant(to_string(tenant.id))

      case ManualJournalSpec.writer().persist(
             ManualJournalSpec,
             tenant,
             canonical,
             payload,
             mutation_context,
             mutation_event,
             [
               actor: nil,
               atomic_companion_evidence: nil,
               command_action: :create,
               finalize_group?: true,
               semantic_action: nil
             ]
             |> maybe_put_opt(:context, Keyword.get(opts, :context))
           ) do
        {:ok, result} -> result.document
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, document} -> {:ok, document}
      {:error, reason} -> {:error, reason}
    end
  end

  defp run_actor_command_in_transaction(
         tenant,
         actor,
         provenance,
         payload,
         canonical,
         target,
         semantic_action,
         opts
       ) do
    surface = Keyword.fetch!(provenance, :surface)
    action = Keyword.fetch!(provenance, :action)
    command_key = Keyword.fetch!(provenance, :idempotency_key)
    event_key = Keyword.get(provenance, :event_idempotency_key, command_key)

    with {:ok, mutation_context} <-
           ResourcePropagation.actor_context(
             :journal_entry,
             actor,
             surface,
             action,
             command_key,
             provenance
           ),
         {:ok, mutation_event} <-
           ResourcePropagation.event_context(
             :journal_entry,
             mutation_context,
             payload,
             event_key,
             target_document_opts(target, provenance)
           ),
         {:ok, result} <-
           ManualJournalSpec.writer().persist(
             ManualJournalSpec,
             tenant,
             canonical,
             payload,
             mutation_context,
             mutation_event,
             writer_opts(actor, action, semantic_action, provenance, opts)
           ) do
      {:ok, result.document}
    end
  end

  defp bootstrap_target(_tenant, nil, _actor), do: {:ok, nil}

  defp bootstrap_target(tenant, entry, actor) do
    case ManualJournalAdapter.bootstrap_head(tenant, entry, actor: actor) do
      {:ok, %{document: document}} -> {:ok, document}
      {:error, _reason} = error -> error
    end
  end

  defp target_document_opts(nil, _provenance), do: []

  defp target_document_opts(entry, provenance) do
    case Keyword.fetch(provenance, :expected_base_content_hash) do
      {:ok, content_hash} ->
        [
          target_document_id: entry.id,
          expected_base_version_id: Keyword.get(provenance, :expected_base_version_id),
          expected_base_content_hash: content_hash
        ]

      :error ->
        [target_document_id: entry.id]
    end
  end

  defp writer_opts(actor, action, semantic_action, provenance, opts) do
    [
      actor: actor,
      atomic_companion_evidence: nil,
      command_action: action,
      finalize_group?: true,
      semantic_action: semantic_action
    ]
    |> maybe_put_opt(:source_evidence, Keyword.get(provenance, :source_evidence))
    |> maybe_put_opt(:context, Keyword.get(opts, :context))
  end

  defp semantic_action(action) when action in [:post, :update_memo, :delete_draft, :reverse],
    do: action

  defp semantic_action(_action), do: nil

  defp merge_semantic_changes(payload, :update_memo, %{"memo" => memo}),
    do: Map.put(payload, "memo", memo)

  defp merge_semantic_changes(payload, :reverse, %{"manual_reversal" => reversal}) do
    metadata = Map.put(payload["metadata"] || %{}, "manual_reversal", reversal)
    Map.put(payload, "metadata", metadata)
  end

  defp merge_semantic_changes(payload, _action, _changes), do: payload

  defp semantic_payload(target, action, changes, provenance) do
    current =
      %{}
      |> ManualJournalAdapter.effective_payload(target)
      |> merge_semantic_changes(action, changes)

    case accepted_semantic_payload(target.tenant_id, target.id, action, provenance) do
      %{} = accepted ->
        if same_semantic_intent?(accepted, action, changes), do: accepted, else: current

      nil ->
        current
    end
  end

  defp accepted_semantic_payload(tenant_id, target_id, action, provenance) do
    surface = Keyword.fetch!(provenance, :surface)
    action_name = Atom.to_string(action)
    command_key = Keyword.fetch!(provenance, :idempotency_key)
    idempotency_scope = "manual_journal_entry:#{surface}:#{action}"
    {^idempotency_scope, key_hash} = Digest.idempotency(idempotency_scope, command_key)
    event_scope = "#{idempotency_scope}:manual_journal_entry"

    CanonicalMutation
    |> join(:inner, [mutation], group in LedgerMutationGroup,
      on: group.id == mutation.mutation_group_id
    )
    |> where(
      [mutation, group],
      mutation.tenant_id == ^tenant_id and mutation.document_id == ^target_id and
        mutation.event_idempotency_scope == ^event_scope and
        group.tenant_id == ^tenant_id and group.idempotency_scope == ^idempotency_scope and
        group.idempotency_key_hash == ^key_hash
    )
    |> select([mutation], mutation.command)
    |> Repo.one()
    |> case do
      %{
        "codec" => "finance.manual_journal_entry",
        "semantic_action" => ^action_name,
        "input_payload" => payload
      }
      when is_map(payload) ->
        payload

      _missing_or_invalid ->
        nil
    end
  end

  defp same_semantic_intent?(accepted, :update_memo, %{"memo" => memo}),
    do: accepted["memo"] == memo

  defp same_semantic_intent?(accepted, :reverse, %{"manual_reversal" => reversal}),
    do: get_in(accepted, ["metadata", "manual_reversal"]) == reversal

  defp same_semantic_intent?(_accepted, action, _changes)
       when action in [:post, :delete_draft],
       do: true

  defp actor_provenance(opts, expected_action) do
    with {:ok, provenance} when is_list(provenance) <- Keyword.fetch(opts, :actor_provenance),
         ^expected_action <- Keyword.get(provenance, :action),
         surface when surface in [:ui, :api, :mcp] <- Keyword.get(provenance, :surface),
         command_key when is_binary(command_key) and command_key != "" <-
           Keyword.get(provenance, :idempotency_key) do
      {:ok, provenance}
    else
      :error -> {:error, :manual_journal_actor_provenance_required}
      _mismatch -> {:error, :manual_journal_command_identity_mismatch}
    end
  end

  defp actor(opts, tenant_id) do
    case Keyword.get(opts, :actor) do
      %Backfill.Actor{} = actor ->
        if Backfill.Actor.tenant_id(actor) == tenant_id,
          do: {:ok, actor},
          else: {:error, :tenant_mismatch}

      _other ->
        {:error, :provenance_actor_required}
    end
  end

  defp system_provenance(opts, tenant_id) do
    with {:ok, %MutationContext{} = context} <- Keyword.fetch(opts, :mutation_context),
         {:ok, %MutationEventContext{} = event} <- Keyword.fetch(opts, :mutation_event),
         false <- Keyword.has_key?(opts, :actor) or Keyword.has_key?(opts, :actor_provenance),
         true <- context.tenant_id == tenant_id,
         true <-
           context.group_kind == :system and context.initiator_kind == :system and
             context.executor_kind == :system,
         true <- is_nil(context.parent_group_id) and is_nil(context.root_group_id),
         true <-
           event.event_idempotency_scope == "#{context.idempotency_scope}:manual_journal_entry",
         true <- event.group_ordinal == 1,
         true <- event.accepted_at == context.accepted_at,
         true <-
           is_nil(event.expected_base_version_id) and
             is_nil(event.expected_base_content_hash) and
             is_nil(event.causation_mutation_id) and is_nil(event.root_mutation_id) do
      {:ok, context, event}
    else
      :error -> {:error, :manual_journal_system_provenance_required}
      _invalid -> {:error, :manual_journal_system_provenance_invalid}
    end
  end

  defp target_matches(provenance, entry) do
    if Keyword.get(provenance, :target_document_id) == entry.id,
      do: :ok,
      else: {:error, :manual_journal_action_identity_mismatch}
  end

  defp tenant(tenant_id) do
    case Tenants.get_tenant(tenant_id) do
      {:ok, tenant} -> {:ok, tenant}
      {:error, :not_found} -> {:error, :manual_journal_tenant_missing}
      {:error, _reason} = error -> error
    end
  end

  defp create_identity(params, tenant_id, %MutationContext{} = context) do
    put_create_identity(params, tenant_id, :system, context.idempotency_key, false)
  end

  defp create_identity(params, tenant_id, provenance) when is_list(provenance) do
    put_create_identity(
      params,
      tenant_id,
      Keyword.fetch!(provenance, :surface),
      Keyword.fetch!(provenance, :idempotency_key),
      Keyword.get(provenance, :source_evidence)
    )
  end

  defp put_create_identity(params, tenant_id, surface, command_key, source_evidence) do
    source_id = ManualJournalCommandIdentity.source_id(tenant_id, surface, command_key)

    params = Map.new(params, fn {key, value} -> {to_string(key), value} end)

    params =
      if source_evidence do
        params
      else
        params
        |> Map.put("source_system", "manual_#{surface}")
        |> Map.put("source_id", source_id)
        |> Map.put("connection_id", nil)
      end

    params
    |> Map.update("lines", [], fn lines ->
      lines
      |> Enum.with_index(1)
      |> Enum.map(fn {line, ordinal} ->
        line = if is_map(line), do: line, else: %{}

        # Stable line identities are assigned at this same command-identity boundary.
        # credo:disable-for-next-line Credo.Check.Refactor.Nesting
        if line_value(line, :line_ref) in [nil, ""] do
          Map.put(
            line,
            "line_ref",
            ManualJournalCommandIdentity.line_ref(tenant_id, command_key, ordinal)
          )
        else
          line
        end
      end)
    end)
  end

  defp resource_attrs_payload(attrs) do
    attrs
    |> Enum.map(fn
      {:lines, lines} ->
        {"lines",
         Enum.map(lines, fn line ->
           line
           |> Map.new(fn {key, value} -> {to_string(key), value} end)
           |> Map.put("line_ref", Map.get(line, :source_line_id))
           |> Map.put("description", Map.get(line, :memo))
           |> Map.drop(["source_line_id", "memo", "tenant_id"])
         end)}

      {key, value} ->
        {to_string(key), value}
    end)
    |> Map.new()
    |> Map.drop(["tenant_id", "lineage_kind", "lineage_key"])
    |> ManualJournalCodec.normalize_payload()
  end

  defp maybe_put_opt(opts, _key, nil), do: opts
  defp maybe_put_opt(opts, key, value), do: Keyword.put(opts, key, value)

  defp ensure_reverses_entry_id_unchanged(entry, params) do
    requested_id =
      cond do
        Map.has_key?(params, "reverses_entry_id") -> Map.get(params, "reverses_entry_id")
        Map.has_key?(params, :reverses_entry_id) -> Map.get(params, :reverses_entry_id)
        true -> :not_provided
      end

    cond do
      requested_id == :not_provided ->
        :ok

      to_string(requested_id) == to_string(entry.reverses_entry_id) ->
        :ok

      true ->
        {:error, {:invalid_payload, %{reverses_entry_id: ["cannot be changed on draft update"]}}}
    end
  end

  defp line_value(line, key) when is_map(line),
    do: Map.get(line, key) || Map.get(line, to_string(key))

  defp line_value(_line, _key), do: nil

  # This mirrors the complete journal contract so the expected base is content-exact.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp payload_from_entry(entry, params) do
    entry_date = param(params, "entry_date") || entry.effective_date || entry.entry_date

    %{
      "id" => entry.id,
      "source_id" => param(params, "source_id") || entry.source_id,
      "source_system" => param(params, "source_system") || entry.source_system,
      "connection_id" => param(params, "connection_id") || entry.connection_id,
      "entry_number" => param(params, "entry_number") || entry.entry_number,
      "entry_date" => entry_date,
      "document_date" => param(params, "document_date") || entry_date,
      "effective_date" => param(params, "effective_date") || entry_date,
      "posting_period" => param(params, "posting_period") || entry.posting_period,
      "status" => atom_string(entry.status),
      "approval_status" => param(params, "approval_status") || atom_string(entry.approval_status),
      "memo" => param(params, "memo") || entry.memo,
      "reverses_entry_id" => entry.reverses_entry_id,
      "currency" => param(params, "currency") || entry.currency,
      "dimensions" => param(params, "dimensions") || entry.dimensions || %{},
      "metadata" => param(params, "metadata") || entry.metadata || %{},
      "lines" => param(params, "lines") || entry_lines(entry.lines)
    }
  end

  defp entry_lines(lines) do
    lines
    |> Enum.sort_by(& &1.line_number)
    |> Enum.map(fn line ->
      %{
        "line_number" => line.line_number,
        "line_ref" => line.source_line_id || "journal-line:#{line.id}",
        "account_id" => line.account_id,
        "account_code" => line.account_code,
        "debit_amount" => line.debit_amount,
        "credit_amount" => line.credit_amount,
        "description" => line.memo,
        "class_id" => line.class_id,
        "location_id" => line.location_id,
        "dimensions" => line.dimensions || %{},
        "metadata" => line.metadata || %{}
      }
    end)
  end

  defp param(params, key), do: Map.get(params, key) || Map.get(params, @param_atom_keys[key])

  defp atom_string(nil), do: nil
  defp atom_string(value) when is_atom(value), do: Atom.to_string(value)
  defp atom_string(value), do: value
end
