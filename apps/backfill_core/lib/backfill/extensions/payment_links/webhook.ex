# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Extensions.PaymentLinks.Webhook do
  @moduledoc "Authenticated host for Stripe checkout completion and expiry deliveries."

  alias Backfill.Extensions.PaymentLinks.CheckoutAuthority
  alias Backfill.Inbound.Finance.PaymentWorkflow
  alias Backfill.Money.Currency
  alias Backfill.Repo
  alias Backfill.TenantContext

  alias Backfill.Provenance.{
    MutationContext,
    PaymentLinkApplication,
    ResourcePropagation
  }

  @doc "Processes one event only after the platform controller verifies its Stripe signature."
  def process_verified(event, raw_body, signature_timestamp, opts \\ []) do
    case payment_link_tenant(event) do
      {:ok, tenant_id} ->
        process_in_transaction(tenant_id, event, raw_body, signature_timestamp, opts)

      :not_payment_link ->
        dispatch(event, raw_body, signature_timestamp, opts)

      :error ->
        dispatch(event, raw_body, signature_timestamp, opts)
    end
  end

  defp process_in_transaction(tenant_id, event, raw_body, signature_timestamp, opts) do
    TenantContext.with(tenant_id, fn ->
      transaction_options = if Repo.in_transaction?(), do: [mode: :savepoint], else: []

      Repo.transaction(
        fn ->
          Repo.put_tenant(tenant_id)

          event
          |> dispatch(raw_body, signature_timestamp, opts)
          |> rollback_error()
        end,
        transaction_options
      )
      |> unwrap_transaction()
    end)
  end

  defp rollback_error({:error, reason}), do: Repo.rollback(reason)
  defp rollback_error(result), do: result

  defp unwrap_transaction({:ok, result}), do: result
  defp unwrap_transaction({:error, reason}), do: {:error, reason}

  defp dispatch(event, raw_body, signature_timestamp, opts) do
    case CheckoutAuthority.claim_verified_event(event, raw_body, signature_timestamp) do
      {:ok, :not_payment_link} ->
        :not_payment_link

      {:ok, %{replay?: true, sidecar: sidecar}} ->
        {:ok, %{replay?: true, effect: sidecar.terminal_effect}}

      {:ok, %{sidecar: %{delivery_event_type: "checkout.session.expired"} = sidecar}} ->
        with {:ok, expired} <- CheckoutAuthority.expire_claimed(sidecar) do
          {:ok, %{replay?: false, effect: expired.terminal_effect}}
        end

      {:ok, %{sidecar: %{delivery_event_type: "checkout.session.completed"} = sidecar}} ->
        complete(sidecar, opts)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp complete(sidecar, opts) do
    case CheckoutAuthority.bind_payment(sidecar) do
      {:ok, binding} -> complete_binding(binding, opts)
      {:error, :payment_link_payment_pending} = error -> {:error, {:retryable, error}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp complete_binding(%{outcome: :terminal, sidecar: sidecar}, _opts) do
    {:ok, %{replay?: false, effect: sidecar.terminal_effect}}
  end

  defp complete_binding(%{outcome: :ready} = binding, opts) do
    with {:ok, amount} <-
           Currency.minor_units_to_major(
             binding.sidecar.expected_amount_minor,
             binding.sidecar.currency
           ),
         {:ok, context} <- context(binding.sidecar),
         payload <- payment_payload(binding, amount),
         payload <- maybe_mutate_payment_payload(payload, opts),
         {:ok, event} <-
           ResourcePropagation.event_context(
             :payment,
             context,
             payload,
             binding.sidecar.delivery_event_id,
             target_document_id: binding.payment.id
           ),
         companion <- PaymentLinkApplication.new(binding.sidecar, context, payload, opts),
         {:ok, result} <-
           PaymentWorkflow.process(
             %{id: binding.sidecar.tenant_id},
             payload,
             command_action: :update,
             default_connection?: false,
             mutation_context: context,
             mutation_event: event,
             quarantine?: false,
             reactor_async?: false,
             atomic_companion: companion,
             atomic_companion_evidence: companion.source_evidence,
             workflow_tracking?: false
           ) do
      {:ok,
       %{
         replay?: result.mutation_outcome == :no_op,
         effect: %{
           "document_id" => result.document_id,
           "mutation_group_id" => result.mutation_group_id,
           "mutation_id" => result.mutation_id,
           "outcome" => to_string(result.mutation_outcome),
           "version_id" => result.document_version_id
         }
       }}
    end
  end

  defp payment_link_tenant(event) do
    session = get_in(event, ["data", "object"])
    metadata = is_map(session) && session["metadata"]

    if event["type"] in ["checkout.session.completed", "checkout.session.expired"] and
         is_map(metadata) and is_binary(metadata["backfill_invoice_id"]),
       do: Ecto.UUID.cast(metadata["backfill_tenant_id"]),
       else: :not_payment_link
  end

  defp context(sidecar) do
    {:ok,
     MutationContext.for_webhook(
       sidecar.tenant_id,
       executor_id: sidecar.delivery_executor_id,
       executor_version: sidecar.delivery_executor_version,
       executor_digest: sidecar.delivery_executor_digest,
       ingress_event_id: sidecar.id,
       provider: "stripe",
       provider_event_id: sidecar.delivery_event_id,
       provider_event_version: sidecar.delivery_event_type,
       idempotency_scope: "stripe-payment-link:#{sidecar.id}",
       idempotency_key: sidecar.delivery_event_id,
       correlation_id: sidecar.raw_body_digest,
       accepted_at: sidecar.delivery_received_at
     )}
  rescue
    ArgumentError -> {:error, :payment_link_mutation_context_invalid}
  end

  defp payment_payload(binding, amount) do
    binding.payment_head.payload
    |> Map.put("payment_id", binding.payment.source_id)
    |> Map.put("source_id", binding.payment.source_id)
    |> Map.put("source_system", binding.payment.source_system)
    |> Map.put("connection_id", binding.payment.connection_id)
    |> Map.put("customer_id", binding.payment.customer_id)
    |> Map.put("invoice_id", binding.sidecar.invoice_id)
    |> Map.put("status", "completed")
    |> Map.put("allocations", [
      %{
        "allocated_at" => DateTime.to_iso8601(binding.sidecar.delivery_received_at),
        "allocation_id" => "stripe-checkout:#{binding.sidecar.id}",
        "amount" => Decimal.to_string(amount, :normal),
        "invoice_id" => binding.sidecar.invoice_id
      }
    ])
  end

  if Application.compile_env(:backfill_core, :environment) == :test do
    defp maybe_mutate_payment_payload(payload, opts) do
      case Keyword.get(opts, :payment_link_payment_payload_test_fun) do
        fun when is_function(fun, 1) -> fun.(payload)
        _fun -> payload
      end
    end
  else
    defp maybe_mutate_payment_payload(payload, _opts), do: payload
  end
end
