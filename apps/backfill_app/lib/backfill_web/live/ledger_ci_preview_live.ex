# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.LedgerCIPreviewLive do
  @moduledoc "Admin-only, read-only speculative LedgerCI transition preview."

  use BackfillWeb, :live_view

  @default_transaction_patch Jason.encode!(%{"payload" => %{}}, pretty: true)
  @default_candidate_config Jason.encode!(
                              %{
                                "account_map" => %{},
                                "dimension_definitions" => [],
                                "exchange_rates" => [],
                                "item_account_assignments" => [],
                                "period_lock" => %{
                                  "books_closed_through" => nil,
                                  "closing_date_enforcement" => "hard_block"
                                },
                                "policy" => %{
                                  "id" => "a1b2c3d4-e5f6-4a5b-8c9d-0e1f2a3b4c5d",
                                  "policy_config" => %{},
                                  "posting_mode" => "auto_post"
                                },
                                "posting_rules" => [],
                                "tenant_settings" => %{
                                  "currency_capability" => "single_currency",
                                  "functional_currency" => "USD",
                                  "posting_mode" => "auto_post"
                                }
                              },
                              pretty: true
                            )

  @impl true
  def mount(_params, _session, socket) do
    tenant_user = socket.assigns[:current_tenant_user]

    if tenant_user && tenant_user.role == :admin do
      {:ok,
       socket
       |> assign(:page_title, "LedgerCI Speculative Preview")
       |> assign(:current_page, :ledger_ci)
       |> assign(:preview_result, nil)
       |> assign(:preview_error, nil)
       |> assign(:preview_form, preview_form())}
    else
      {:ok, push_navigate(socket, to: "/")}
    end
  end

  @impl true
  def handle_event("preview", %{"preview" => params}, socket) do
    with {:ok, transaction_patch} <- decode_json(params["transaction_patch"]),
         {:ok, candidate_config} <- decode_json(params["candidate_config"]),
         {:ok, result} <-
           preview_facade().preview(
             %{
               base_version_id: params["base_version_id"],
               transaction_patch: transaction_patch,
               candidate_config: candidate_config
             },
             tenant: socket.assigns.selected_tenant.id,
             actor: socket.assigns.actor
           ) do
      {:noreply,
       socket
       |> assign(:preview_result, result)
       |> assign(:preview_error, nil)
       |> assign(:preview_form, to_form(params, as: :preview))}
    else
      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:preview_result, nil)
         |> assign(:preview_error, preview_error(reason))
         |> assign(:preview_form, to_form(params, as: :preview))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="h-full overflow-y-auto bg-base-200 p-6" id="ledger-ci-speculative-preview">
      <div class="mx-auto max-w-6xl space-y-6">
        <header>
          <h1 class="text-2xl font-semibold text-base-content">LedgerCI Transition Preview</h1>
          <p class="mt-1 max-w-3xl text-sm text-base-content/60">
            Evaluate a hypothetical transaction edit and policy configuration against the current ledger without changing the books.
          </p>
        </header>

        <section class="rounded-lg border border-neutral bg-base-100 p-5">
          <.form for={@preview_form} id="ledger-ci-preview-form" phx-submit="preview" class="space-y-4">
            <.input
              field={@preview_form[:base_version_id]}
              type="text"
              label="Base canonical version ID"
              required
            />
            <.input
              field={@preview_form[:transaction_patch]}
              type="textarea"
              label="Hypothetical transaction patch (JSON)"
              rows="8"
              required
            />
            <.input
              field={@preview_form[:candidate_config]}
              type="textarea"
              label="Candidate policy and configuration (JSON)"
              rows="18"
              required
            />
            <button type="submit" class="btn btn-primary" phx-disable-with="Planning…">
              Preview ledger impact
            </button>
          </.form>
        </section>

        <div :if={@preview_error} id="ledger-ci-preview-error" class="alert alert-error">
          {@preview_error}
        </div>

        <section
          :if={@preview_result}
          id="speculative-preview-result"
          data-certification="speculative"
          data-approvable="false"
          class="space-y-5 rounded-lg border-2 border-warning/60 bg-warning/5 p-5"
        >
          <div class="flex flex-wrap items-center justify-between gap-3">
            <div>
              <span id="speculative-preview-badge" class="badge badge-warning badge-lg">
                Speculative — not certified
              </span>
              <p class="mt-2 text-sm text-base-content/70">
                This result has no attested evidence handle and cannot be approved or applied.
              </p>
            </div>
            <div class="text-right">
              <p class="text-xs uppercase tracking-wide text-base-content/50">Planner latency</p>
              <p id="speculative-preview-latency" class="font-mono text-lg font-semibold">
                {format_latency(@preview_result.planner_latency_ms)} ms
              </p>
            </div>
          </div>

          <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            <.metric label="Plan status" value={Phoenix.Naming.humanize(@preview_result.plan.status)} />
            <.metric label="Entries created" value={length(@preview_result.plan.entries_created)} />
            <.metric label="Entries reversed" value={length(@preview_result.plan.entries_reversed)} />
            <.metric label="Entries superseded" value={length(@preview_result.plan.entries_superseded)} />
          </div>

          <div>
            <p class="text-xs uppercase tracking-wide text-base-content/50">Semantic hash</p>
            <code id="speculative-preview-semantic-hash" class="break-all text-sm">
              {@preview_result.plan.semantic_hash}
            </code>
          </div>

          <div :if={@preview_result.plan.escalations != []}>
            <h2 class="font-semibold">Expanded review required</h2>
            <ul id="speculative-preview-escalations" class="mt-2 list-disc space-y-1 pl-5 text-sm">
              <li :for={escalation <- @preview_result.plan.escalations}>
                {Phoenix.Naming.humanize(escalation.code)}
              </li>
            </ul>
          </div>

          <div>
            <h2 class="font-semibold">Invariant checks</h2>
            <ul id="speculative-preview-invariants" class="mt-2 space-y-2 text-sm">
              <li :for={invariant <- @preview_result.plan.invariant_results} class="flex gap-2">
                <span class={if invariant.status == :passed, do: "text-success", else: "text-error"}>
                  {Phoenix.Naming.humanize(invariant.status)}
                </span>
                <span>{Phoenix.Naming.humanize(invariant.name)}</span>
              </li>
            </ul>
          </div>

          <div :if={@preview_result.plan.entries_created != []}>
            <h2 class="font-semibold">Proposed entries</h2>
            <div class="mt-2 space-y-3" id="speculative-preview-entries">
              <article
                :for={entry <- @preview_result.plan.entries_created}
                class="rounded border border-neutral/60 bg-base-100 p-3 text-sm"
              >
                <div class="flex justify-between gap-3">
                  <span>{Phoenix.Naming.humanize(entry.role)}</span>
                  <span>{Phoenix.Naming.humanize(entry.status)}</span>
                </div>
                <p class="mt-1 text-xs text-base-content/50">
                  {length(entry.lines)} line(s) · {entry.posting_period}
                </p>
              </article>
            </div>
          </div>
        </section>
      </div>
    </div>
    """
  end

  attr(:label, :string, required: true)
  attr(:value, :any, required: true)

  defp metric(assigns) do
    ~H"""
    <div class="rounded border border-neutral/60 bg-base-100 p-3">
      <p class="text-xs uppercase tracking-wide text-base-content/50">{@label}</p>
      <p class="mt-1 font-semibold">{@value}</p>
    </div>
    """
  end

  defp preview_form do
    to_form(
      %{
        "base_version_id" => "",
        "transaction_patch" => @default_transaction_patch,
        "candidate_config" => @default_candidate_config
      },
      as: :preview
    )
  end

  defp decode_json(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      {:ok, _decoded} -> {:error, :json_object_required}
      {:error, _reason} -> {:error, :invalid_json}
    end
  end

  defp decode_json(_value), do: {:error, :invalid_json}

  defp preview_error(:invalid_json),
    do: "Transaction and configuration inputs must be valid JSON."

  defp preview_error(:json_object_required), do: "Each JSON input must contain an object."
  defp preview_error(reason), do: "Preview could not be planned: #{inspect(reason)}"

  defp format_latency(milliseconds), do: :erlang.float_to_binary(milliseconds / 1, decimals: 2)

  defp preview_facade do
    Application.get_env(
      :backfill_app,
      :ledger_ci_speculative_preview_facade,
      Backfill.LedgerCI.SpeculativePreview
    )
  end
end
