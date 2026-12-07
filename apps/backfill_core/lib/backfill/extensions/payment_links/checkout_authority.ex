# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Extensions.PaymentLinks.CheckoutAuthority do
  @moduledoc """
  Persists and authenticates hosted-checkout authority.

  Stripe event metadata may route a request into one tenant RLS context, but only
  the server-created checkout sidecar and payment-link record authorize effects.
  """

  import Ecto.Query

  alias Backfill.Extensions.PaymentLinks.CheckoutSession
  alias Backfill.Money.Currency
  alias Backfill.Provenance.Codecs.Payment, as: PaymentCodec
  alias Backfill.Provenance.{Digest, StoredIntegrity}
  alias Backfill.Repo
  alias Backfill.Resources.ExtensionData
  alias Backfill.Resources.Finance.{Invoice, Payment}
  alias Backfill.TenantContext

  @extension_key "payment_links"
  @invoice_types ["finance.invoice", "invoice"]
  @provider "stripe"
  @checkout_executor_id "Backfill.Extensions.PaymentLinks/Checkout"
  @delivery_executor_id "Backfill.Extensions.PaymentLinks/Webhook"
  @signature_tolerance_seconds 300

  @doc "Persists the exact Checkout Session and captured Invoice/link heads before redirect."
  def record_checkout_session(%Invoice{} = invoice, session) when is_map(session) do
    tenant_transaction(invoice.tenant_id, fn ->
      with {:ok, authority} <- lock_checkout_authority(invoice),
           {:ok, sidecar} <- persist_checkout_session(authority, session) do
        sidecar
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def record_checkout_session(_invoice, _session),
    do: {:error, :payment_link_checkout_session_invalid}

  @doc "Serializes checkout POST retries and reuses the exact still-active Stripe Session."
  def create_or_reuse_checkout_session(%Invoice{} = invoice, token, create_fun)
      when is_function(create_fun, 0) do
    tenant_transaction(invoice.tenant_id, fn ->
      with {:ok, authority} <- lock_checkout_authority(invoice),
           %{"token" => ^token, "link_type" => "backfill"} <- authority.link.data,
           true <- is_binary(token) and token != "" do
        create_or_reuse_provider_session(authority, create_fun)
      else
        {:error, reason} -> Repo.rollback(reason)
        _invalid -> Repo.rollback(:invalid_token)
      end
    end)
  end

  def create_or_reuse_checkout_session(_invoice, _token, _create_fun),
    do: {:error, :payment_link_checkout_session_invalid}

  defp create_or_reuse_provider_session(authority, create_fun) do
    case reusable_sidecar(authority) do
      %CheckoutSession{} = sidecar -> provider_session(sidecar)
      nil -> create_provider_session(authority, create_fun)
    end
  end

  defp create_provider_session(authority, create_fun) do
    with {:ok, session} <- create_fun.(),
         {:ok, sidecar} <- persist_checkout_session(authority, session) do
      provider_session(sidecar, session)
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  @doc "Claims one signature-verified Stripe delivery against its unique sidecar."
  def claim_verified_event(event, raw_body, signature_timestamp)
      when is_map(event) and is_binary(raw_body) and is_integer(signature_timestamp) do
    session = get_in(event, ["data", "object"])
    tenant_id = session && get_in(session, ["metadata", "backfill_tenant_id"])

    with :ok <- validate_signature_timestamp(signature_timestamp) do
      claim_tenant_event(tenant_id, event, session, raw_body, signature_timestamp)
    end
  end

  def claim_verified_event(_event, _raw_body, _timestamp),
    do: {:error, :payment_link_delivery_invalid}

  defp claim_tenant_event(tenant_id, event, session, raw_body, signature_timestamp) do
    case Ecto.UUID.cast(tenant_id) do
      {:ok, tenant_id} ->
        tenant_transaction(tenant_id, fn ->
          tenant_id
          |> lock_sidecar_by_session(session && session["id"])
          |> claim_sidecar(event, session, raw_body, signature_timestamp)
        end)

      :error ->
        if payment_link_event?(event, session),
          do: {:error, :payment_link_event_metadata_mismatch},
          else: {:ok, :not_payment_link}
    end
  end

  defp claim_sidecar(nil, event, session, _raw_body, _signature_timestamp) do
    if payment_link_event?(event, session),
      do: Repo.rollback(:payment_link_checkout_authority_missing),
      else: :not_payment_link
  end

  defp claim_sidecar(sidecar, event, session, raw_body, signature_timestamp) do
    with :ok <- validate_delivery(sidecar, event, session, raw_body),
         {:ok, claimed} <-
           claim_delivery(sidecar, event, session, raw_body, signature_timestamp) do
      %{sidecar: claimed, replay?: claimed.status in ["paid", "expired", "superseded"]}
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  @doc "Locks one sidecar for its atomic companion or sidecar-only expiry transaction."
  def lock_sidecar(tenant_id, sidecar_id) do
    CheckoutSession
    |> where([row], row.tenant_id == ^tenant_id and row.id == ^sidecar_id)
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  @doc "Locks and authenticates the exact extension-data payment-link row."
  def lock_link_for_sidecar(%CheckoutSession{} = sidecar) do
    with {:ok, link} <- lock_link(sidecar.tenant_id, sidecar.invoice_id),
         true <- link.id == sidecar.extension_data_id,
         true <-
           get_in(link.data || %{}, [
             "checkout_sessions",
             sidecar.checkout_session_id,
             "checkout_authority_id"
           ]) == sidecar.id do
      {:ok, link}
    else
      false -> {:error, :payment_link_sidecar_link_mismatch}
      {:error, _reason} = error -> error
    end
  end

  @doc "Authenticates the captured immutable Invoice head."
  def authenticate_invoice_head(%CheckoutSession{} = sidecar) do
    with {:ok, %{version: head}} <-
           StoredIntegrity.current_head(sidecar.tenant_id, sidecar.invoice_id, @invoice_types),
         true <- head.id == sidecar.invoice_version_id,
         true <- StoredIntegrity.content_hash(head) == sidecar.invoice_content_hash do
      {:ok, head}
    else
      false -> {:error, :payment_link_invoice_head_changed}
      {:error, _reason} -> {:error, :payment_link_invoice_head_invalid}
    end
  end

  @doc "Binds the authoritative existing Payment and its exact immutable head."
  def bind_payment(%CheckoutSession{} = claimed) do
    tenant_transaction(claimed.tenant_id, fn ->
      with %CheckoutSession{} = sidecar <- lock_sidecar(claimed.tenant_id, claimed.id),
           :ok <- require_claimed_delivery(sidecar),
           {:ok, link} <- lock_link_for_sidecar(sidecar) do
        bind_payment_for_link(sidecar, link)
      else
        nil -> Repo.rollback(:payment_link_sidecar_missing)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp bind_payment_for_link(sidecar, %{data: %{"status" => "active"}} = link) do
    with {:ok, invoice_head} <- authenticate_invoice_head(sidecar),
         {:ok, payment} <- find_payment(sidecar),
         {:ok, %{version: payment_head}} <-
           StoredIntegrity.current_head(sidecar.tenant_id, payment.id, [
             "finance.payment",
             "payment"
           ]),
         {:ok, root_authority} <- payment_root_authority(sidecar, payment, payment_head),
         {:ok, sidecar} <-
           persist_payment_binding(sidecar, payment, payment_head, root_authority["digest"]) do
      %{
        outcome: :ready,
        sidecar: sidecar,
        link: link,
        invoice_head: invoice_head,
        payment: payment,
        payment_head: payment_head,
        payment_root_authority: root_authority
      }
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp bind_payment_for_link(sidecar, %{data: %{"status" => "paid"}} = link) do
    case supersede_completion(sidecar, link) do
      {:ok, sidecar} -> %{outcome: :terminal, sidecar: sidecar}
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp bind_payment_for_link(_sidecar, _link),
    do: Repo.rollback(:payment_link_not_active)

  @doc "Reloads and authenticates the exact Payment head and sidecar-bound root constraints."
  def authenticate_payment_root(%CheckoutSession{} = sidecar, locator, payload)
      when is_map(locator) and is_map(payload) do
    payment =
      Payment
      |> where(
        [row],
        row.tenant_id == ^sidecar.tenant_id and row.id == ^sidecar.payment_id
      )
      |> lock("FOR UPDATE")
      |> Repo.one()

    with %Payment{} = payment <- payment,
         {:ok, %{version: head}} <-
           StoredIntegrity.current_head(sidecar.tenant_id, payment.id, [
             "finance.payment",
             "payment"
           ]),
         true <- head.id == sidecar.payment_version_id,
         true <- StoredIntegrity.content_hash(head) == sidecar.payment_content_hash,
         {:ok, authority} <- payment_root_authority(sidecar, payment, head),
         true <- authority["digest"] == sidecar.payment_root_digest,
         :ok <- validate_payment_root_payload(authority, locator, payload) do
      {:ok, %{authority: authority, head: head, payment: payment}}
    else
      nil -> {:error, :payment_link_payment_missing}
      false -> {:error, :payment_link_payment_head_changed}
      {:error, _reason} = error -> error
    end
  end

  def authenticate_payment_root(_sidecar, _locator, _payload),
    do: {:error, :payment_link_payment_root_invalid}

  @doc "Builds the exact server-owned Payment root authority for one captured checkout."
  def payment_root_authority(%CheckoutSession{} = sidecar, %Payment{} = payment, head) do
    with {:ok, expected_amount} <-
           Currency.minor_units_to_major(sidecar.expected_amount_minor, sidecar.currency),
         {:ok, head_amount} <- Decimal.cast(Map.get(head.payload, "amount")),
         true <- Decimal.eq?(head_amount, expected_amount),
         true <-
           String.upcase(to_string(Map.get(head.payload, "currency"))) ==
             String.upcase(sidecar.currency),
         true <- payment.source_system == @provider,
         true <- payment.source_id == sidecar.payment_intent_id do
      locator = %{
        "connection_id" => payment.connection_id,
        "source_id" => payment.source_id,
        "source_system" => payment.source_system
      }

      expected_payload =
        %{
          "amount" => expected_amount,
          "currency" => String.upcase(sidecar.currency),
          "invoice_id" => sidecar.invoice_id,
          "connection_id" => locator["connection_id"],
          "source_id" => locator["source_id"],
          "source_system" => locator["source_system"],
          "allocations" => [
            %{
              "allocated_at" => DateTime.to_iso8601(sidecar.delivery_received_at),
              "allocation_id" => "stripe-checkout:#{sidecar.id}",
              "amount" => expected_amount,
              "final_allocation" => false,
              "invoice_id" => sidecar.invoice_id
            }
          ]
        }
        |> PaymentCodec.normalize_payload()

      constraints = %{
        "allocations" => expected_payload["allocations"],
        "amount" => expected_payload["amount"],
        "currency" => String.upcase(expected_payload["currency"]),
        "invoice_id" => expected_payload["invoice_id"],
        "target_locator" => locator
      }

      state = %{
        "checkout_authority_id" => sidecar.id,
        "delivery_executor_digest" => sidecar.delivery_executor_digest,
        "delivery_event_id" => sidecar.delivery_event_id,
        "invoice_content_hash" => sidecar.invoice_content_hash,
        "invoice_id" => sidecar.invoice_id,
        "invoice_version_id" => sidecar.invoice_version_id,
        "payment_content_hash" => StoredIntegrity.content_hash(head),
        "payment_id" => payment.id,
        "payment_version_id" => head.id,
        "raw_body_digest" => sidecar.raw_body_digest,
        "root_constraints" => constraints,
        "tenant_id" => sidecar.tenant_id
      }

      {:ok,
       %{
         "digest" => Digest.component("payment-link-root-authority", state),
         "schema_version" => 1,
         "state" => state
       }}
    else
      false -> {:error, :payment_link_payment_root_mismatch}
      :error -> {:error, :payment_link_payment_amount_invalid}
      {:error, _reason} = error -> error
    end
  end

  @doc "Applies an authenticated expiry as a sidecar-only transaction."
  def expire_claimed(%CheckoutSession{} = claimed) do
    tenant_transaction(claimed.tenant_id, fn ->
      with %CheckoutSession{} = sidecar <- lock_sidecar(claimed.tenant_id, claimed.id),
           :ok <- require_expiry_delivery(sidecar),
           {:ok, link} <- lock_link_for_sidecar(sidecar) do
        expire_for_link(sidecar, link)
      else
        nil -> Repo.rollback(:payment_link_sidecar_missing)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp expire_for_link(sidecar, %{data: %{"status" => "paid"}} = link) do
    with {:ok, sidecar} <- persist_expiry(sidecar),
         {:ok, _link} <- update_link_session_status(link, sidecar, "expired") do
      sidecar
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp expire_for_link(sidecar, %{data: %{"status" => "active"}} = link) do
    with {:ok, _invoice_head} <- authenticate_invoice_head(sidecar),
         :ok <- authenticate_expiry_payment(sidecar),
         {:ok, sidecar} <- persist_expiry(sidecar),
         {:ok, link} <- update_link_session_status(link, sidecar, "expired"),
         {:ok, _link} <- maybe_expire_link(link, sidecar) do
      sidecar
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp expire_for_link(_sidecar, _link), do: Repo.rollback(:payment_link_not_active)

  defp maybe_expire_link(link, sidecar) do
    active_sidecar =
      CheckoutSession
      |> where(
        [row],
        row.tenant_id == ^sidecar.tenant_id and row.invoice_id == ^sidecar.invoice_id and
          row.id != ^sidecar.id and row.status in ["active", "received"]
      )
      |> select([row], row.id)
      |> limit(1)
      |> lock("FOR UPDATE")
      |> Repo.one()

    if active_sidecar, do: {:ok, link}, else: update_link(link, %{"status" => "expired"})
  end

  @doc "Recomputes the immutable delivery digest stored in the webhook group."
  def delivery_executor_digest(%CheckoutSession{} = sidecar) do
    Digest.component("payment-link-verified-delivery", %{
      "api_version" => sidecar.delivery_api_version,
      "checkout_session_id" => sidecar.checkout_session_id,
      "executor_id" => sidecar.delivery_executor_id,
      "executor_version" => sidecar.delivery_executor_version,
      "event_id" => sidecar.delivery_event_id,
      "event_type" => sidecar.delivery_event_type,
      "raw_body_digest" => sidecar.raw_body_digest,
      "signature_timestamp" => sidecar.signature_timestamp,
      "tenant_id" => sidecar.tenant_id
    })
  end

  @doc "Writes the payment-link JSON projection while its row is locked."
  def update_link(link, updates) when is_map(updates) do
    data = Map.merge(link.data || %{}, updates)
    now = DateTime.utc_now()

    {count, _} =
      ExtensionData
      |> where([row], row.id == ^link.id and row.tenant_id == ^link.tenant_id)
      |> Repo.update_all(set: [data: data, updated_at: now])

    if count == 1,
      do: {:ok, %{link | data: data, updated_at: now}},
      else: {:error, :payment_link_missing}
  end

  defp lock_link(tenant_id, invoice_id) do
    case ExtensionData
         |> where(
           [row],
           row.tenant_id == ^tenant_id and row.extension_key == @extension_key and
             row.resource_type == "invoice" and row.resource_id == ^invoice_id
         )
         |> lock("FOR UPDATE")
         |> Repo.all() do
      [link] -> {:ok, link}
      [] -> {:error, :payment_link_missing}
      _ -> {:error, :payment_link_ambiguous}
    end
  end

  defp require_active_link(%{data: %{"status" => "active"}}), do: :ok
  defp require_active_link(_link), do: {:error, :payment_link_not_active}

  defp lock_checkout_authority(%Invoice{} = invoice) do
    with {:ok, link} <- lock_link(invoice.tenant_id, invoice.id),
         :ok <- require_active_link(link),
         {:ok, persisted_invoice} <- lock_invoice(invoice.tenant_id, invoice.id),
         {:ok, %{version: head}} <-
           StoredIntegrity.current_head(invoice.tenant_id, invoice.id, @invoice_types),
         true <- persisted_invoice.id == head.document_id,
         {:ok, amount_minor} <-
           Currency.major_units_to_minor(
             persisted_invoice.total_amount,
             persisted_invoice.currency
           ) do
      {:ok,
       %{
         amount_minor: amount_minor,
         head: head,
         invoice: persisted_invoice,
         link: link
       }}
    else
      false -> {:error, :payment_link_invoice_head_mismatch}
      {:error, _reason} = error -> error
    end
  end

  defp lock_invoice(tenant_id, invoice_id) do
    case Invoice
         |> where([invoice], invoice.tenant_id == ^tenant_id and invoice.id == ^invoice_id)
         |> lock("FOR UPDATE")
         |> Repo.one() do
      nil -> {:error, :payment_link_invoice_missing}
      invoice -> {:ok, invoice}
    end
  end

  defp validate_session_response(session, tenant_id, invoice_id) do
    metadata = session["metadata"] || %{}

    cond do
      metadata != %{} and metadata["backfill_tenant_id"] != tenant_id ->
        {:error, :payment_link_checkout_tenant_mismatch}

      metadata != %{} and metadata["backfill_invoice_id"] != invoice_id ->
        {:error, :payment_link_checkout_invoice_mismatch}

      true ->
        :ok
    end
  end

  defp persist_checkout_session(authority, session) do
    with {:ok, session_id} <- required_string(session["id"], :checkout_session_id_missing),
         :ok <-
           validate_session_response(
             session,
             authority.invoice.tenant_id,
             authority.invoice.id
           ),
         {:ok, sidecar} <- insert_or_reuse_sidecar(authority, session, session_id),
         {:ok, _link} <- put_link_session(authority.link, sidecar) do
      {:ok, sidecar}
    end
  end

  defp insert_or_reuse_sidecar(authority, session, session_id) do
    existing =
      CheckoutSession
      |> where(
        [row],
        row.tenant_id == ^authority.invoice.tenant_id and row.provider == @provider and
          row.checkout_session_id == ^session_id
      )
      |> lock("FOR UPDATE")
      |> Repo.one()

    if existing do
      validate_reused_sidecar(existing, authority, session)
    else
      insert_sidecar(authority, session, session_id)
    end
  end

  defp insert_sidecar(authority, session, session_id) do
    release = release_identity()
    invoice = authority.invoice
    link = authority.link
    head = authority.head

    attrs = %{
      tenant_id: invoice.tenant_id,
      extension_data_id: link.id,
      invoice_id: invoice.id,
      invoice_version_id: head.id,
      invoice_content_hash: StoredIntegrity.content_hash(head),
      provider: @provider,
      checkout_session_id: session_id,
      checkout_url: session["url"],
      stripe_payment_link_id: session["payment_link"],
      expected_amount_minor: authority.amount_minor,
      currency: invoice.currency |> to_string() |> String.downcase(),
      status: "active",
      executor_id: @checkout_executor_id,
      executor_version: release,
      executor_digest: release
    }

    %CheckoutSession{}
    |> Ecto.Changeset.change(attrs)
    |> Repo.insert()
  end

  defp put_link_session(link, sidecar) do
    sessions = get_in(link.data || %{}, ["checkout_sessions"]) || %{}

    sessions =
      Map.put(sessions, sidecar.checkout_session_id, %{
        "checkout_authority_id" => sidecar.id,
        "provider" => sidecar.provider,
        "status" => sidecar.status
      })

    update_link(link, %{
      "checkout_authority_id" => sidecar.id,
      "checkout_sessions" => sessions,
      "stripe_checkout_session_id" => sidecar.checkout_session_id
    })
  end

  defp validate_reused_sidecar(sidecar, authority, session) do
    actual = %{
      checkout_url: sidecar.checkout_url,
      currency: sidecar.currency,
      expected_amount_minor: sidecar.expected_amount_minor,
      extension_data_id: sidecar.extension_data_id,
      invoice_content_hash: sidecar.invoice_content_hash,
      invoice_id: sidecar.invoice_id,
      invoice_version_id: sidecar.invoice_version_id,
      payment_link_id: sidecar.stripe_payment_link_id,
      status: sidecar.status,
      tenant_id: sidecar.tenant_id
    }

    expected = %{
      checkout_url: session["url"],
      currency: authority.invoice.currency |> to_string() |> String.downcase(),
      expected_amount_minor: authority.amount_minor,
      extension_data_id: authority.link.id,
      invoice_content_hash: StoredIntegrity.content_hash(authority.head),
      invoice_id: authority.invoice.id,
      invoice_version_id: authority.head.id,
      payment_link_id: session["payment_link"],
      status: "active",
      tenant_id: authority.invoice.tenant_id
    }

    if actual == expected,
      do: {:ok, sidecar},
      else: {:error, :payment_link_checkout_session_reuse_mismatch}
  end

  defp reusable_sidecar(authority) do
    invoice_content_hash = StoredIntegrity.content_hash(authority.head)
    session_ids = Map.keys(authority.link.data["checkout_sessions"] || %{})

    session_identity = [
      tenant_id: authority.invoice.tenant_id,
      provider: @provider,
      invoice_id: authority.invoice.id,
      extension_data_id: authority.link.id,
      invoice_version_id: authority.head.id,
      invoice_content_hash: invoice_content_hash,
      expected_amount_minor: authority.amount_minor,
      status: "active"
    ]

    CheckoutSession
    |> where(^session_identity)
    |> where([row], row.checkout_session_id in ^session_ids and not is_nil(row.checkout_url))
    |> order_by([row], desc: row.inserted_at, desc: row.id)
    |> limit(1)
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  defp provider_session(sidecar, session \\ %{}) do
    session
    |> Map.put("id", sidecar.checkout_session_id)
    |> Map.put("object", "checkout.session")
    |> Map.put("payment_link", sidecar.stripe_payment_link_id)
    |> Map.put("url", sidecar.checkout_url)
  end

  defp lock_sidecar_by_session(_tenant_id, session_id) when not is_binary(session_id), do: nil

  defp lock_sidecar_by_session(tenant_id, session_id) do
    CheckoutSession
    |> where(
      [row],
      row.tenant_id == ^tenant_id and row.provider == @provider and
        row.checkout_session_id == ^session_id
    )
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  defp require_claimed_delivery(%CheckoutSession{
         status: status,
         delivery_event_id: event_id,
         delivery_event_type: "checkout.session.completed",
         raw_body_digest: digest
       })
       when status in ["received", "paid"] and is_binary(event_id) and is_binary(digest),
       do: :ok

  defp require_claimed_delivery(_sidecar), do: {:error, :payment_link_delivery_not_claimed}

  defp require_expiry_delivery(%CheckoutSession{
         status: "received",
         delivery_event_id: event_id,
         delivery_event_type: "checkout.session.expired",
         raw_body_digest: digest
       })
       when is_binary(event_id) and is_binary(digest),
       do: :ok

  defp require_expiry_delivery(%CheckoutSession{status: "expired"}), do: :ok
  defp require_expiry_delivery(_sidecar), do: {:error, :payment_link_expiry_delivery_invalid}

  defp authenticate_expiry_payment(%CheckoutSession{payment_intent_id: nil, payment_id: nil}),
    do: :ok

  defp authenticate_expiry_payment(%CheckoutSession{} = sidecar) do
    with {:ok, payment} <- find_payment(sidecar),
         {:ok, %{version: head}} <-
           StoredIntegrity.current_head(sidecar.tenant_id, payment.id, [
             "finance.payment",
             "payment"
           ]),
         true <- is_nil(sidecar.payment_id) or sidecar.payment_id == payment.id,
         true <- is_nil(sidecar.payment_version_id) or sidecar.payment_version_id == head.id,
         true <-
           is_nil(sidecar.payment_content_hash) or
             sidecar.payment_content_hash == StoredIntegrity.content_hash(head) do
      :ok
    else
      false -> {:error, :payment_link_expiry_payment_head_changed}
      {:error, _reason} = error -> error
    end
  end

  defp persist_expiry(%CheckoutSession{status: "expired"} = sidecar), do: {:ok, sidecar}

  defp persist_expiry(sidecar) do
    terminal = %{
      "checkout_authority_id" => sidecar.id,
      "event_id" => sidecar.delivery_event_id,
      "event_type" => sidecar.delivery_event_type,
      "outcome" => "sidecar_only"
    }

    sidecar
    |> Ecto.Changeset.change(%{
      status: "expired",
      terminal_effect: terminal,
      terminal_at: DateTime.utc_now()
    })
    |> Repo.update()
  end

  defp find_payment(%CheckoutSession{payment_intent_id: payment_intent_id} = sidecar)
       when is_binary(payment_intent_id) and payment_intent_id != "" do
    payments =
      Payment
      |> where(
        [payment],
        payment.tenant_id == ^sidecar.tenant_id and payment.source_system == "stripe" and
          (payment.source_id == ^payment_intent_id or
             fragment("?->>'payment_intent' = ?", payment.metadata, ^payment_intent_id))
      )
      |> order_by([payment], asc: payment.id)
      |> lock("FOR UPDATE")
      |> Repo.all()

    case payments do
      [payment] -> {:ok, payment}
      [] -> {:error, :payment_link_payment_pending}
      _ -> {:error, :payment_link_payment_ambiguous}
    end
  end

  defp find_payment(_sidecar), do: {:error, :payment_link_payment_intent_missing}

  defp persist_payment_binding(sidecar, payment, head, root_digest) do
    content_hash = StoredIntegrity.content_hash(head)

    cond do
      is_nil(sidecar.payment_id) ->
        sidecar
        |> Ecto.Changeset.change(%{
          payment_id: payment.id,
          payment_version_id: head.id,
          payment_content_hash: content_hash,
          payment_root_digest: root_digest
        })
        |> Repo.update()

      sidecar.payment_id == payment.id and sidecar.payment_version_id == head.id and
        sidecar.payment_content_hash == content_hash and
          sidecar.payment_root_digest == root_digest ->
        {:ok, sidecar}

      true ->
        {:error, :payment_link_payment_head_changed}
    end
  end

  defp validate_payment_root_payload(authority, locator, payload) do
    normalized = PaymentCodec.normalize_payload(payload)

    actual = %{
      "allocations" => Map.get(normalized, "allocations"),
      "amount" => Map.get(normalized, "amount"),
      "currency" => normalized |> Map.get("currency") |> to_string() |> String.upcase(),
      "invoice_id" => Map.get(normalized, "invoice_id"),
      "target_locator" => PaymentCodec.target_locator!(normalized)
    }

    expected = get_in(authority, ["state", "root_constraints"])

    if actual == expected and locator == expected["target_locator"],
      do: :ok,
      else: {:error, :payment_link_payment_root_mismatch}
  rescue
    ArgumentError -> {:error, :payment_link_payment_root_mismatch}
  end

  defp supersede_completion(sidecar, link) do
    paid_authority_id = get_in(link.data, ["paid_checkout_authority_id"])

    if is_binary(paid_authority_id) and paid_authority_id != sidecar.id do
      terminal = %{
        "checkout_authority_id" => sidecar.id,
        "event_id" => sidecar.delivery_event_id,
        "event_type" => sidecar.delivery_event_type,
        "outcome" => "superseded",
        "settled_checkout_authority_id" => paid_authority_id
      }

      with {:ok, _link} <- update_link_session_status(link, sidecar, "superseded") do
        sidecar
        |> Ecto.Changeset.change(%{
          status: "superseded",
          terminal_effect: terminal,
          terminal_at: DateTime.utc_now()
        })
        |> Repo.update()
      end
    else
      {:error, :payment_link_paid_authority_invalid}
    end
  end

  defp update_link_session_status(link, sidecar, status) do
    sessions = get_in(link.data || %{}, ["checkout_sessions"]) || %{}
    existing = Map.get(sessions, sidecar.checkout_session_id, %{})
    sessions = Map.put(sessions, sidecar.checkout_session_id, Map.put(existing, "status", status))
    update_link(link, %{"checkout_sessions" => sessions})
  end

  defp validate_delivery(sidecar, event, session, raw_body) do
    raw_digest = :crypto.hash(:sha256, raw_body) |> Base.encode16(case: :lower)

    with :ok <- validate_event_identity(event),
         :ok <- validate_event_objects(event, session),
         :ok <- validate_event_metadata(sidecar, session),
         :ok <- validate_checkout_identity(sidecar, session),
         :ok <- validate_completed_amount(sidecar, event["type"], session) do
      validate_delivery_replay(sidecar, event, raw_digest)
    end
  end

  defp validate_event_identity(%{"id" => id, "type" => type})
       when is_binary(id) and id != "" and
              type in ["checkout.session.completed", "checkout.session.expired"],
       do: :ok

  defp validate_event_identity(_event), do: {:error, :payment_link_event_identity_invalid}

  defp validate_event_objects(%{"object" => "event"}, %{"object" => "checkout.session"}),
    do: :ok

  defp validate_event_objects(_event, _session),
    do: {:error, :payment_link_event_object_invalid}

  defp validate_event_metadata(sidecar, session) do
    metadata = session["metadata"] || %{}

    if metadata["backfill_tenant_id"] == sidecar.tenant_id and
         metadata["backfill_invoice_id"] == sidecar.invoice_id,
       do: :ok,
       else: {:error, :payment_link_event_metadata_mismatch}
  end

  defp validate_checkout_identity(sidecar, session) do
    cond do
      session["id"] != sidecar.checkout_session_id ->
        {:error, :payment_link_checkout_session_mismatch}

      not is_nil(sidecar.stripe_payment_link_id) and
          session["payment_link"] != sidecar.stripe_payment_link_id ->
        {:error, :payment_link_provider_link_mismatch}

      true ->
        :ok
    end
  end

  defp validate_completed_amount(_sidecar, "checkout.session.expired", _session), do: :ok

  defp validate_completed_amount(sidecar, "checkout.session.completed", session) do
    if session["amount_total"] == sidecar.expected_amount_minor and
         String.downcase(to_string(session["currency"])) == sidecar.currency,
       do: :ok,
       else: {:error, :payment_link_amount_mismatch}
  end

  defp validate_delivery_replay(%CheckoutSession{delivery_event_id: nil}, _event, _digest),
    do: :ok

  defp validate_delivery_replay(sidecar, event, raw_digest) do
    if sidecar.delivery_event_id == event["id"] and
         sidecar.delivery_event_type == event["type"] and sidecar.raw_body_digest == raw_digest,
       do: :ok,
       else: {:error, :payment_link_delivery_replay_mismatch}
  end

  defp claim_delivery(sidecar, event, session, raw_body, signature_timestamp) do
    raw_digest = :crypto.hash(:sha256, raw_body) |> Base.encode16(case: :lower)

    if sidecar.delivery_event_id do
      {:ok, sidecar}
    else
      received_at = DateTime.utc_now()
      delivery_release = release_identity()

      claimed = %{
        delivery_event_id: event["id"],
        delivery_event_type: event["type"],
        delivery_api_version: event["api_version"],
        signature_timestamp: signature_timestamp,
        raw_body_digest: raw_digest,
        delivery_received_at: received_at,
        delivery_executor_id: @delivery_executor_id,
        delivery_executor_version: delivery_release,
        payment_intent_id: session["payment_intent"],
        status: "received"
      }

      candidate = struct(sidecar, claimed)

      claimed =
        Map.put(claimed, :delivery_executor_digest, delivery_executor_digest(candidate))

      sidecar
      |> Ecto.Changeset.change(claimed)
      |> Repo.update()
    end
  end

  defp required_string(value, _reason) when is_binary(value) and value != "", do: {:ok, value}
  defp required_string(_value, reason), do: {:error, reason}

  defp validate_signature_timestamp(timestamp) do
    if abs(System.system_time(:second) - timestamp) <= @signature_tolerance_seconds,
      do: :ok,
      else: {:error, :payment_link_signature_timestamp_invalid}
  end

  defp payment_link_event?(event, session) do
    event["type"] in ["checkout.session.completed", "checkout.session.expired"] and
      is_map(session) and is_map(session["metadata"]) and
      is_binary(session["metadata"]["backfill_invoice_id"])
  end

  defp release_identity do
    System.get_env("BACKFILL_RELEASE_DIGEST") ||
      Application.get_env(:backfill_core, :release_digest) ||
      "backfill_core:" <> to_string(Application.spec(:backfill_core, :vsn) || "unknown")
  end

  defp tenant_transaction(tenant_id, fun) do
    if Repo.in_transaction?() do
      {:ok, fun.()}
    else
      TenantContext.with(tenant_id, fn -> start_tenant_transaction(tenant_id, fun) end)
    end
  end

  defp start_tenant_transaction(tenant_id, fun) do
    Repo.transaction(fn ->
      Repo.put_tenant(to_string(tenant_id))
      fun.()
    end)
    |> unwrap_transaction()
  end

  defp unwrap_transaction({:ok, result}), do: {:ok, result}
  defp unwrap_transaction({:error, reason}), do: {:error, reason}
end
