# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.SpeculativePreview do
  @moduledoc """
  Read-only facade for fast, explicitly uncertified ledger transition previews.

  The facade loads the current document state with the requesting actor, builds
  a content-addressed candidate manifest from hypothetical transaction and
  configuration input, and invokes `TransitionPlanner` without persisting any
  version, policy run, journal entry, evidence, or certification record.
  """

  alias Backfill.Domains.{Document, Ledger, Workflow}
  alias Backfill.LedgerCI.{CanonicalJSON, TransitionPlanner}
  alias Backfill.Policies.{ExecutionInputs, Registry}
  alias Backfill.Resources.Finance.JournalEntry

  require Ash.Query

  @transaction_patch_fields ~w(currency document_date effective_date payload total_amount)

  defmodule Result do
    @moduledoc "A structurally unapprovable speculative planner result."

    @type t :: %__MODULE__{
            kind: :speculative,
            certified?: false,
            approvable?: false,
            base_version_id: Ecto.UUID.t(),
            hypothetical_version_id: Ecto.UUID.t(),
            plan: Backfill.LedgerCI.TransitionPlanner.Plan.t(),
            planner_latency_ms: float()
          }

    @enforce_keys [:base_version_id, :hypothetical_version_id, :plan, :planner_latency_ms]
    defstruct kind: :speculative,
              certified?: false,
              approvable?: false,
              base_version_id: nil,
              hypothetical_version_id: nil,
              plan: nil,
              planner_latency_ms: nil
  end

  @type preview_attrs :: %{
          required(:base_version_id) => Ecto.UUID.t(),
          required(:transaction_patch) => map(),
          required(:candidate_config) => map()
        }

  @doc "Plans a hypothetical transition against actor-authorized tenant state."
  @spec preview(preview_attrs(), keyword()) :: {:ok, Result.t()} | {:error, term()}
  def preview(attrs, opts) when is_map(attrs) and is_list(opts) do
    actor = Keyword.fetch!(opts, :actor)
    tenant_id = Keyword.fetch!(opts, :tenant)
    base_version_id = Map.fetch!(attrs, :base_version_id)
    transaction_patch = Map.fetch!(attrs, :transaction_patch)
    candidate_config = Map.fetch!(attrs, :candidate_config)

    with {:ok, base_version} <-
           Document.get_canonical_document_version(base_version_id,
             tenant: tenant_id,
             actor: actor
           ),
         {:ok, hypothetical_version} <-
           hypothetical_version(base_version, transaction_patch, candidate_config),
         {:ok, policy_bundle} <- prepared_bundle(hypothetical_version, candidate_config),
         {:ok, current_runs} <- current_runs(base_version.document_id, tenant_id, actor),
         {:ok, current_entries} <- current_entries(current_runs, tenant_id, actor) do
      preview_prepared(
        hypothetical_version,
        policy_bundle,
        current_runs,
        current_entries,
        base_version_id: base_version.id
      )
    end
  end

  @doc "Runs the pure planner and wraps it in a result that has no approval or evidence handle."
  @spec preview_prepared(map(), map(), [map()], [map()], keyword()) ::
          {:ok, Result.t()} | {:error, term()}
  def preview_prepared(
        hypothetical_version,
        policy_bundle,
        current_runs,
        current_entries,
        opts \\ []
      ) do
    started_at = System.monotonic_time()

    result =
      TransitionPlanner.plan_transition(
        hypothetical_version,
        policy_bundle,
        current_runs,
        current_entries,
        []
      )

    planner_latency_ms =
      System.monotonic_time()
      |> Kernel.-(started_at)
      |> System.convert_time_unit(:native, :microsecond)
      |> Kernel./(1_000)

    case result do
      {:ok, plan} ->
        {:ok,
         %Result{
           base_version_id: Keyword.get(opts, :base_version_id, hypothetical_version.id),
           hypothetical_version_id: hypothetical_version.id,
           plan: plan,
           planner_latency_ms: planner_latency_ms
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp current_runs(document_id, tenant_id, actor) do
    Workflow.list_policy_runs(
      query: [filter: [canonical_document_id: document_id]],
      tenant: tenant_id,
      actor: actor
    )
  end

  defp current_entries([], _tenant_id, _actor), do: {:ok, []}

  defp current_entries(runs, tenant_id, actor) do
    run_ids = Enum.map(runs, & &1.id)

    query =
      JournalEntry
      |> Ash.Query.filter(policy_id in ^run_ids)
      |> Ash.Query.load(:lines)

    Ledger.list_journal_entries(query: query, tenant: tenant_id, actor: actor)
  end

  defp hypothetical_version(base, patch, candidate_config) when is_map(patch) do
    unknown_fields = Map.keys(patch) -- @transaction_patch_fields

    if unknown_fields == [] do
      with {:ok, total_amount} <- decimal(Map.get(patch, "total_amount", base.total_amount)),
           {:ok, document_date} <- date(Map.get(patch, "document_date", base.document_date)),
           {:ok, effective_date} <-
             optional_date(Map.get(patch, "effective_date", base.effective_date)),
           {:ok, payload} <- payload(base.payload, Map.get(patch, "payload", %{})) do
        proposal_hash =
          CanonicalJSON.sha256(%{
            base_version_id: base.id,
            transaction_patch: patch,
            candidate_config: candidate_config
          })

        version = %{
          id: uuid_from_hash(proposal_hash),
          tenant_id: base.tenant_id,
          document_id: base.document_id,
          parent_version_id: base.id,
          document_type: base.document_type,
          document_date: document_date,
          effective_date: effective_date,
          currency: Map.get(patch, "currency", base.currency),
          total_amount: total_amount,
          payload: payload
        }

        {:ok, Map.put(version, :payload_hash, CanonicalJSON.sha256(version))}
      end
    else
      {:error, {:unsupported_transaction_patch_fields, Enum.sort(unknown_fields)}}
    end
  end

  defp hypothetical_version(_base, _patch, _candidate_config),
    do: {:error, :invalid_transaction_patch}

  defp prepared_bundle(version, candidate_config) when is_map(candidate_config) do
    policy = field(candidate_config, :policy)
    policy_id = field(policy, :id)

    with true <- is_map(policy) or {:error, :candidate_policy_required},
         true <- is_binary(policy_id) or {:error, :candidate_policy_id_required},
         {:ok, module} <- Registry.get_policy(policy_id) do
      config_component =
        candidate_config
        |> Map.delete("clock_component")
        |> Map.delete(:clock_component)

      code_component = %{
        policy_module: %{
          name: inspect(module),
          digest: CanonicalJSON.sha256(%{module: inspect(module)})
        }
      }

      clock_component =
        field(candidate_config, :clock_component) ||
          %{
            tenant_timezone: "Etc/UTC",
            effective_date: Date.to_iso8601(version.effective_date || version.document_date)
          }

      manifest = content_addressed_manifest(config_component, code_component, clock_component)
      ExecutionInputs.from_manifest(manifest, version)
    end
  end

  defp prepared_bundle(_version, _candidate_config), do: {:error, :invalid_candidate_config}

  defp content_addressed_manifest(config, code, clock) do
    config_hash = CanonicalJSON.sha256(config)
    code_hash = CanonicalJSON.sha256(code)
    clock_hash = CanonicalJSON.sha256(clock)

    %{
      schema_version: 1,
      config_component: config,
      config_hash: config_hash,
      code_component: code,
      code_hash: code_hash,
      clock_component: clock,
      clock_hash: clock_hash,
      composite_hash:
        CanonicalJSON.sha256(%{
          schema_version: 1,
          config_hash: config_hash,
          code_hash: code_hash,
          clock_hash: clock_hash
        })
    }
  end

  defp payload(base, patch) when is_map(base) and is_map(patch), do: {:ok, Map.merge(base, patch)}
  defp payload(_base, _patch), do: {:error, :invalid_payload_patch}

  defp decimal(%Decimal{} = value), do: {:ok, value}

  defp decimal(value) do
    case Decimal.cast(value) do
      {:ok, decimal} -> {:ok, decimal}
      :error -> {:error, :invalid_total_amount}
    end
  end

  defp date(%Date{} = value), do: {:ok, value}

  defp date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, parsed} -> {:ok, parsed}
      {:error, _reason} -> {:error, :invalid_document_date}
    end
  end

  defp date(_value), do: {:error, :invalid_document_date}

  defp optional_date(nil), do: {:ok, nil}
  defp optional_date(value), do: date(value)

  defp uuid_from_hash(hash) do
    <<uuid::binary-size(16), _rest::binary>> = Base.decode16!(hash, case: :mixed)
    {:ok, value} = Ecto.UUID.load(uuid)
    value
  end

  defp field(map, key) when is_map(map) do
    Map.get(map, key) || Map.get(map, Atom.to_string(key))
  end

  defp field(_value, _key), do: nil
end
