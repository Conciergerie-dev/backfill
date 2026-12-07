# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.PaymentLinkApplication do
  @moduledoc """
  Authenticated cross-resource companion for one hosted Stripe checkout completion.

  The existing Payment is the sole shared-writer root. The companion proves the
  signed-delivery sidecar, captured Invoice head, exact Payment head, and reciprocal
  payment-link row before delegating Invoice/application effects to
  `PaymentApplication`. Terminal link metadata is written last in the same transaction.
  """

  alias Backfill.Extensions.PaymentLinks.{CheckoutAuthority, CheckoutSession}

  alias Backfill.Provenance.{
    Digest,
    MutationContext,
    PaymentApplication,
    ResourceAtomicCompanion
  }

  alias Backfill.Repo

  @behaviour ResourceAtomicCompanion

  @enforce_keys [:tenant_id, :sidecar_id, :payment_application, :source_evidence]
  defstruct @enforce_keys ++ [:fault_stage]

  def new(%CheckoutSession{} = sidecar, %MutationContext{} = context, payload, opts \\ []) do
    inner = PaymentApplication.new(context, :apply, :update, payload, opts)

    %__MODULE__{
      tenant_id: sidecar.tenant_id,
      sidecar_id: sidecar.id,
      payment_application: inner,
      source_evidence: evidence(sidecar, context, inner.source_evidence),
      fault_stage: Keyword.get(opts, :payment_link_application_fault)
    }
  end

  @impl ResourceAtomicCompanion
  def source_evidence(%__MODULE__{source_evidence: evidence}), do: evidence

  @impl ResourceAtomicCompanion
  def group_kind(%__MODULE__{}), do: :webhook

  @impl ResourceAtomicCompanion
  def prepare_atomic(
        %__MODULE__{} = companion,
        %MutationContext{} = context,
        %{input_payload: payload, opts: opts, target_locator: locator} = claim
      ) do
    with %CheckoutSession{} = sidecar <-
           CheckoutAuthority.lock_sidecar(companion.tenant_id, companion.sidecar_id),
         :ok <- validate_context(companion, context, sidecar),
         {:ok, link} <- CheckoutAuthority.lock_link_for_sidecar(sidecar),
         {:ok, invoice_head} <- CheckoutAuthority.authenticate_invoice_head(sidecar),
         {:ok, root_binding} <-
           CheckoutAuthority.authenticate_payment_root(sidecar, locator, payload),
         :ok <- validate_evidence(companion, context, sidecar, root_binding.authority),
         {:ok, inner_state} <-
           PaymentApplication.prepare_atomic(companion.payment_application, context, claim) do
      {:ok,
       %{
         invoice_head: invoice_head,
         inner_state: inner_state,
         link: link,
         opts: opts,
         root_binding: root_binding,
         sidecar: sidecar
       }}
    else
      nil -> {:error, :payment_link_sidecar_missing}
      {:error, _reason} = error -> error
    end
  end

  def prepare_atomic(_companion, _context, _claim),
    do: {:error, :payment_link_application_invalid}

  @impl ResourceAtomicCompanion
  def complete_atomic(
        %__MODULE__{} = companion,
        %{sidecar: sidecar, link: link, inner_state: inner_state},
        effect
      ) do
    payment_application = %{
      companion.payment_application
      | source_evidence: companion.source_evidence
    }

    with {:ok, effect} <-
           PaymentApplication.complete_atomic(payment_application, inner_state, effect),
         :ok <- maybe_fault(companion, :before_terminal),
         {:ok, link} <- complete_link(link, sidecar, effect),
         {:ok, _sidecar} <- complete_sidecar(sidecar, effect, link) do
      {:ok, Map.put(effect, :payment_link_application, terminal_effect(effect))}
    end
  end

  def complete_atomic(_companion, _state, _effect),
    do: {:error, :payment_link_application_invalid}

  defp validate_context(companion, context, sidecar) do
    with :ok <- validate_tenant(companion, context, sidecar),
         :ok <- validate_webhook_context(context, sidecar),
         :ok <- validate_delivery_context(context, sidecar),
         :ok <- validate_executor_context(context, sidecar) do
      validate_sidecar_status(sidecar)
    end
  end

  defp validate_tenant(companion, context, sidecar) do
    if companion.tenant_id == context.tenant_id and sidecar.tenant_id == context.tenant_id,
      do: :ok,
      else: {:error, :tenant_mismatch}
  end

  defp validate_webhook_context(context, sidecar) do
    if context.group_kind == :webhook and context.ingress_event_id == sidecar.id,
      do: :ok,
      else: {:error, :payment_link_webhook_context_mismatch}
  end

  defp validate_delivery_context(context, sidecar) do
    if context.provider == "stripe" and context.provider_event_id == sidecar.delivery_event_id and
         context.provider_event_version == sidecar.delivery_event_type,
       do: :ok,
       else: {:error, :payment_link_delivery_context_mismatch}
  end

  defp validate_executor_context(context, sidecar) do
    if context.executor_id == sidecar.delivery_executor_id and
         context.executor_version == sidecar.delivery_executor_version and
         context.executor_digest == CheckoutAuthority.delivery_executor_digest(sidecar),
       do: :ok,
       else: {:error, :payment_link_executor_context_mismatch}
  end

  defp validate_sidecar_status(%{status: "received"}), do: :ok
  defp validate_sidecar_status(_sidecar), do: {:error, :payment_link_sidecar_not_ready}

  defp validate_evidence(companion, context, sidecar, root_authority) do
    expected =
      evidence(
        sidecar,
        context,
        companion.payment_application.source_evidence,
        root_authority
      )

    if companion.source_evidence == expected,
      do: :ok,
      else: {:error, :payment_link_application_evidence_mismatch}
  end

  defp complete_link(link, sidecar, effect) do
    sessions = get_in(link.data || %{}, ["checkout_sessions"]) || %{}
    current = Map.get(sessions, sidecar.checkout_session_id, %{})
    sessions = Map.put(sessions, sidecar.checkout_session_id, Map.put(current, "status", "paid"))

    CheckoutAuthority.update_link(link, %{
      "amount_received" => sidecar.expected_amount_minor,
      "checkout_sessions" => sessions,
      "currency" => sidecar.currency,
      "paid_at" => DateTime.to_iso8601(DateTime.utc_now()),
      "paid_checkout_authority_id" => sidecar.id,
      "payment_document_id" => effect.document.id,
      "payment_mutation_id" => effect.mutation.id,
      "payment_version_id" => effect.version.id,
      "status" => "paid",
      "stripe_checkout_session_id" => sidecar.checkout_session_id,
      "stripe_payment_intent_id" => sidecar.payment_intent_id
    })
  end

  defp complete_sidecar(sidecar, effect, _link) do
    terminal = terminal_effect(effect)

    sidecar
    |> Ecto.Changeset.change(%{
      status: "paid",
      mutation_group_id: effect.mutation_group.id,
      mutation_id: effect.mutation.id,
      result_version_id: effect.version.id,
      terminal_effect: terminal,
      terminal_at: DateTime.utc_now()
    })
    |> Repo.update()
  end

  defp terminal_effect(effect) do
    %{
      "document_id" => effect.document.id,
      "mutation_group_id" => effect.mutation_group.id,
      "mutation_id" => effect.mutation.id,
      "outcome" => to_string(effect.outcome),
      "version_id" => effect.version.id
    }
  end

  defp evidence(sidecar, context, payment_application_evidence, root_authority \\ nil) do
    root_digest =
      case root_authority do
        %{"digest" => digest} -> digest
        _ -> sidecar.payment_root_digest
      end

    payment_link_state = %{
      "checkout_authority_id" => sidecar.id,
      "delivery_executor_digest" => sidecar.delivery_executor_digest,
      "delivery_event_id" => sidecar.delivery_event_id,
      "invoice_content_hash" => sidecar.invoice_content_hash,
      "invoice_id" => sidecar.invoice_id,
      "invoice_version_id" => sidecar.invoice_version_id,
      "payment_application_digest" => payment_application_evidence["digest"],
      "payment_content_hash" => sidecar.payment_content_hash,
      "payment_id" => sidecar.payment_id,
      "payment_root_digest" => root_digest,
      "payment_version_id" => sidecar.payment_version_id,
      "raw_body_digest" => sidecar.raw_body_digest,
      "tenant_id" => context.tenant_id
    }

    state =
      payment_application_evidence
      |> Map.fetch!("state")
      |> Map.put("payment_link", payment_link_state)

    %{
      "digest" => Digest.component("payment-application-authority", state),
      "kind" => "payment_application_authority",
      "schema_version" => 1,
      "state" => state
    }
  end

  defp maybe_fault(%{fault_stage: stage}, stage), do: {:error, :payment_link_application_fault}
  defp maybe_fault(_companion, _stage), do: :ok
end
