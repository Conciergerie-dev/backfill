# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Money.CurrencyCapability do
  @moduledoc """
  Validates changes to a tenant's currency capability against its accounting data.

  Transitions are deliberately adjacent. Advancing to foreign posting requires
  resolved ledger history and active realized-FX accounts; full multi-currency
  additionally requires no open foreign-document quarantine and active unrealized-FX
  accounts. Rolling back disables new behavior without rewriting retained documents
  or posted ledger snapshots.
  """

  alias Backfill.Domains.Platform
  alias Backfill.Money.OperationalEvents
  alias Backfill.Repo

  @states [:single_currency, :foreign_documents, :foreign_posting, :multi_currency]
  @realized_slots ["realized_fx_gain", "realized_fx_loss"]
  @unrealized_slots ["unrealized_fx_gain", "unrealized_fx_loss"]

  @type capability :: :single_currency | :foreign_documents | :foreign_posting | :multi_currency

  @spec plan(Ecto.UUID.t(), capability() | String.t()) :: {:ok, map()} | {:error, map()}
  def plan(tenant_id, target) do
    with {:ok, target} <- normalize_target(target) do
      Repo.with_tenant(tenant_id, fn -> build_plan(tenant_id, target) end)
    end
  end

  @spec transition(Ecto.UUID.t(), capability() | String.t(), keyword()) ::
          {:ok, Backfill.Resources.Tenant.t()} | {:error, map() | term()}
  def transition(tenant_id, target, opts \\ []) do
    with {:ok, target} <- normalize_target(target) do
      run_transition(tenant_id, target, opts)
    end
  end

  defp run_transition(tenant_id, target, opts) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant_id)
      Repo.advisory_xact_lock("currency_capability", tenant_id)
      apply_plan(build_plan(tenant_id, target), opts)
    end)
  end

  defp apply_plan({:ok, %{blockers: [], tenant: tenant} = plan}, opts),
    do: transition_tenant(tenant, plan, opts)

  defp apply_plan({:ok, plan}, _opts) do
    Repo.rollback(%{
      type: :currency_capability_transition_blocked,
      from: plan.from,
      to: plan.to,
      blockers: plan.blockers,
      health: plan.health
    })
  end

  defp apply_plan({:error, reason}, _opts), do: Repo.rollback(reason)

  defp build_plan(tenant_id, target) do
    tenant = Platform.get_tenant!(tenant_id, tenant: tenant_id, authorize?: false)
    from = tenant.currency_capability

    with :ok <- validate_adjacency(from, target) do
      health = health(tenant_id, tenant.functional_currency)

      {:ok,
       %{
         tenant: tenant,
         from: from,
         to: target,
         direction: direction(from, target),
         health: health,
         blockers: blockers(from, target, health)
       }}
    end
  end

  defp transition_tenant(tenant, %{from: from, to: to, health: health}, opts) do
    if from == to do
      tenant
    else
      ash_opts =
        [tenant: tenant.id]
        |> Keyword.merge(
          case Keyword.fetch(opts, :actor) do
            {:ok, actor} -> [actor: actor]
            :error -> [authorize?: false]
          end
        )

      case Platform.transition_tenant_currency_capability(tenant, to, ash_opts) do
        {:ok, updated} ->
          OperationalEvents.record(tenant.id, :capability_transition,
            currency: tenant.functional_currency,
            reason: "#{from}->#{to}",
            source: "currency_capability",
            metadata: %{
              "from" => to_string(from),
              "to" => to_string(to),
              "health" => stringify_health(health)
            }
          )

          updated

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end
  end

  defp health(tenant_id, functional_currency) do
    %{
      unresolved_legacy_entries:
        scalar(
          """
          SELECT COUNT(*)
          FROM finance_journal_entries
          WHERE tenant_id = $1::uuid
            AND currency_conversion_status = 'legacy_unresolved'
          """,
          tenant_id
        ),
      open_foreign_quarantines:
        scalar(
          """
          SELECT COUNT(*)
          FROM quarantine_records
          WHERE tenant_id = $1::uuid
            AND status IN ('open', 'investigating')
            AND (
              reason IN ('missing_rate', 'stale_rate', 'unsupported_currency')
              OR details->>'currency' IS NOT NULL
              OR payload->>'currency' IS NOT NULL
            )
          """,
          tenant_id
        ),
      retained_foreign_documents:
        scalar(
          """
          SELECT COUNT(*)
          FROM canonical_versions
          WHERE tenant_id = $1::uuid
            AND latest = TRUE
            AND document_status != 'voided'
            AND currency != $2
          """,
          tenant_id,
          functional_currency
        ),
      foreign_postings:
        scalar(
          """
          SELECT COUNT(DISTINCT entry.id)
          FROM finance_journal_entries AS entry
          JOIN finance_journal_entry_lines AS line
            ON line.journal_entry_id = entry.id
           AND line.tenant_id = entry.tenant_id
          WHERE entry.tenant_id = $1::uuid
            AND entry.status IN ('posted', 'pending_reversal', 'reversed', 'superseded')
            AND line.transaction_currency IS NOT NULL
            AND line.transaction_currency != $2
          """,
          tenant_id,
          functional_currency
        ),
      active_fx_slots: active_fx_slots(tenant_id)
    }
  end

  defp blockers(from, target, health) do
    if direction(from, target) == :advance do
      []
      |> maybe_block(
        target in [:foreign_posting, :multi_currency] and
          health.unresolved_legacy_entries > 0,
        :unresolved_legacy_entries,
        health.unresolved_legacy_entries
      )
      |> maybe_block(
        target == :multi_currency and health.open_foreign_quarantines > 0,
        :open_foreign_quarantines,
        health.open_foreign_quarantines
      )
      |> add_missing_slot_blockers(required_slots(target), health.active_fx_slots)
    else
      []
    end
  end

  defp maybe_block(blockers, true, code, count), do: [%{code: code, count: count} | blockers]
  defp maybe_block(blockers, false, _code, _count), do: blockers

  defp add_missing_slot_blockers(blockers, required, active) do
    case required -- active do
      [] -> blockers
      missing -> [%{code: :missing_fx_account_slots, slots: missing} | blockers]
    end
  end

  defp required_slots(:foreign_posting), do: @realized_slots
  defp required_slots(:multi_currency), do: @realized_slots ++ @unrealized_slots
  defp required_slots(_target), do: []

  defp active_fx_slots(tenant_id) do
    sql = """
    SELECT slot
    FROM finance_accounts
    WHERE tenant_id = $1::uuid
      AND active = TRUE
      AND slot = ANY($2::text[])
    ORDER BY slot
    """

    %{rows: rows} =
      Repo.query!(sql, [
        Ecto.UUID.dump!(tenant_id),
        @realized_slots ++ @unrealized_slots
      ])

    Enum.map(rows, &List.first/1)
  end

  defp scalar(sql, tenant_id, value \\ nil) do
    params = [Ecto.UUID.dump!(tenant_id)] ++ if(value, do: [value], else: [])
    %{rows: [[count]]} = Repo.query!(sql, params)
    count
  end

  defp validate_adjacency(capability, capability), do: :ok

  defp validate_adjacency(from, to) do
    if abs(state_index(from) - state_index(to)) == 1 do
      :ok
    else
      {:error, %{type: :non_adjacent_currency_capability_transition, from: from, to: to}}
    end
  end

  defp direction(from, to) do
    cond do
      state_index(to) > state_index(from) -> :advance
      state_index(to) < state_index(from) -> :rollback
      true -> :unchanged
    end
  end

  defp state_index(capability), do: Enum.find_index(@states, &(&1 == capability))

  defp normalize_target(target) when target in @states, do: {:ok, target}

  defp normalize_target(target) when is_binary(target) do
    case Enum.find(@states, &(Atom.to_string(&1) == target)) do
      nil -> {:error, %{type: :invalid_currency_capability, value: target}}
      capability -> {:ok, capability}
    end
  end

  defp normalize_target(target),
    do: {:error, %{type: :invalid_currency_capability, value: inspect(target)}}

  defp stringify_health(health) do
    health
    |> Map.update!(:active_fx_slots, &Enum.sort/1)
    |> Map.new(fn {key, value} -> {to_string(key), value} end)
  end
end
