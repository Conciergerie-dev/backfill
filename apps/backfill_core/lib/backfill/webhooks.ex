# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Webhooks do
  @moduledoc """
  Outbound webhook endpoint registration and delivery primitives.
  """
  import Ecto.Query

  alias Backfill.Platform.CapabilityBroker
  alias Backfill.Platform.HttpAllowlist
  alias Backfill.Repo
  alias Backfill.Webhooks.Events
  alias Backfill.Webhooks.OutboundDelivery
  alias Backfill.Webhooks.OutboundEndpoint
  alias Backfill.Workers.OutboundWebhookDeliveryWorker

  @delivery_unique_period 86_400
  # Only 4,000 characters are retained for diagnostics. Bound the wire body to
  # 16 KiB (enough for that many four-byte UTF-8 characters) before buffering.
  @max_response_bytes 16_384

  @type endpoint_result :: {:ok, OutboundEndpoint.t(), String.t()} | {:error, Ecto.Changeset.t()}

  @spec list_endpoints(String.t(), map()) :: {[OutboundEndpoint.t()], non_neg_integer()}
  def list_endpoints(tenant_id, %{limit: limit, offset: offset}) do
    Repo.with_tenant(tenant_id, fn ->
      query =
        OutboundEndpoint
        |> where([endpoint], endpoint.tenant_id == ^tenant_id)
        |> order_by([endpoint], desc: endpoint.inserted_at)

      total_count = Repo.aggregate(query, :count, :id)

      records =
        query
        |> limit(^limit)
        |> offset(^offset)
        |> Repo.all()

      {records, total_count}
    end)
  end

  @spec create_endpoint(String.t(), map()) :: endpoint_result()
  def create_endpoint(tenant_id, attrs) when is_binary(tenant_id) and is_map(attrs) do
    secret = generate_secret()

    attrs =
      attrs
      |> Map.put("tenant_id", tenant_id)
      |> Map.put_new("event_types", ["*"])
      |> Map.put("secret", secret)
      |> Map.put("secret_prefix", String.slice(secret, 0, 14) <> "...")
      |> Map.put_new("status", "active")

    Repo.transaction(fn ->
      Repo.put_tenant(tenant_id)

      case %OutboundEndpoint{} |> OutboundEndpoint.changeset(attrs) |> Repo.insert() do
        {:ok, endpoint} -> {endpoint, secret}
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
    |> case do
      {:ok, {endpoint, secret}} -> {:ok, endpoint, secret}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, changeset}
    end
  end

  @spec valid_event_types() :: [String.t()]
  def valid_event_types, do: ["*" | Events.event_keys()]

  @spec delete_endpoint(String.t(), String.t()) ::
          {:ok, OutboundEndpoint.t()} | {:error, :not_found | Ecto.Changeset.t()}
  def delete_endpoint(tenant_id, endpoint_id) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant_id)

      endpoint =
        OutboundEndpoint
        |> where([endpoint], endpoint.tenant_id == ^tenant_id and endpoint.id == ^endpoint_id)
        |> Repo.one()

      with %OutboundEndpoint{} = endpoint <- endpoint,
           {:ok, deleted} <- Repo.delete(endpoint) do
        deleted
      else
        nil -> Repo.rollback(:not_found)
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  @spec dispatch_event(String.t(), String.t(), map(), String.t(), keyword()) ::
          {:ok, non_neg_integer()}
  def dispatch_event(tenant_id, event_key, payload, event_id, opts \\ [])
      when is_binary(tenant_id) and is_binary(event_key) and is_map(payload) and
             is_binary(event_id) do
    insert_fun = Keyword.get(opts, :insert_fun, &Oban.insert/1)
    endpoints = subscribed_endpoints(tenant_id, event_key)

    dispatched =
      Enum.count(endpoints, fn endpoint ->
        enqueue_delivery(tenant_id, endpoint, event_key, payload, event_id, insert_fun)
      end)

    {:ok, dispatched}
  end

  @spec get_delivery_with_endpoint(String.t(), String.t()) :: OutboundDelivery.t() | nil
  def get_delivery_with_endpoint(tenant_id, delivery_id) do
    Repo.with_tenant(tenant_id, fn ->
      OutboundDelivery
      |> where([delivery], delivery.tenant_id == ^tenant_id and delivery.id == ^delivery_id)
      |> preload(:endpoint)
      |> Repo.one()
    end)
  end

  @spec deliver(OutboundDelivery.t(), pos_integer(), function()) ::
          :ok | {:error, term()} | {:cancel, term()}
  def deliver(%OutboundDelivery{} = delivery, attempt, request_fun \\ &Req.post/2) do
    case CapabilityBroker.authorize(:webhook) do
      :ok ->
        deliver_authorized(delivery, attempt, request_fun)

      {:error, %CapabilityBroker.DeniedError{capability: capability}} ->
        {:cancel, {:capability_denied, capability}}
    end
  end

  defp deliver_authorized(delivery, attempt, request_fun) do
    body = Jason.encode!(event_body(delivery))
    timestamp = System.system_time(:second) |> to_string()
    signature = standard_webhook_signature(delivery.endpoint.secret, delivery.id, timestamp, body)

    headers = [
      {"content-type", "application/json"},
      {"user-agent", "Backfill-Webhooks/1.0"},
      {"webhook-id", delivery.id},
      {"webhook-timestamp", timestamp},
      {"webhook-signature", signature}
    ]

    case prepare_delivery_request(delivery.endpoint.url, body, headers) do
      {:ok, request_url, request_opts} ->
        request_fun.(request_url, request_opts)
        |> handle_delivery_response(delivery, attempt)

      {:error, reason} ->
        handle_delivery_response({:error, reason}, delivery, attempt)
    end
  end

  defp prepare_delivery_request(url, body, headers) do
    request = HttpAllowlist.prepare_request!(url, %{"http" => [url]})

    request_opts =
      [
        body: body,
        headers: headers,
        receive_timeout: 10_000
      ]
      |> Kernel.++(HttpAllowlist.req_options())
      |> Keyword.merge(
        raw: true,
        compressed: false,
        decode_body: false,
        into: &capture_response_body/2
      )
      |> HttpAllowlist.put_security_connect_options(request.connect_options)

    {:ok, request.url, request_opts}
  rescue
    error -> {:error, error}
  end

  defp capture_response_body({:data, data}, {request, response}) do
    body = response.body || ""
    remaining = @max_response_bytes - byte_size(body)
    captured = binary_part(data, 0, min(byte_size(data), remaining))
    response = %{response | body: body <> captured}

    if byte_size(response.body) == @max_response_bytes,
      do: {:halt, {request, response}},
      else: {:cont, {request, response}}
  end

  defp subscribed_endpoints(tenant_id, event_key) do
    Repo.with_tenant(tenant_id, fn ->
      OutboundEndpoint
      |> where([endpoint], endpoint.tenant_id == ^tenant_id and endpoint.status == "active")
      |> Repo.all()
      |> Enum.filter(fn endpoint ->
        "*" in endpoint.event_types or event_key in endpoint.event_types
      end)
    end)
  end

  defp enqueue_delivery(tenant_id, endpoint, event_key, payload, event_id, insert_fun) do
    attrs = %{
      tenant_id: tenant_id,
      endpoint_id: endpoint.id,
      event_id: event_id,
      event_key: event_key,
      payload: payload,
      status: "queued"
    }

    with {:ok, delivery} <- create_delivery(tenant_id, attrs),
         {:ok, job} <-
           %{tenant_id: tenant_id, delivery_id: delivery.id}
           |> OutboundWebhookDeliveryWorker.new(
             unique: [period: @delivery_unique_period, keys: [:tenant_id, :delivery_id]],
             meta: %{tenant_id: tenant_id, event_key: event_key}
           )
           |> insert_fun.() do
      job.conflict? != true
    else
      _error -> false
    end
  end

  defp create_delivery(tenant_id, attrs) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant_id)

      case %OutboundDelivery{} |> OutboundDelivery.changeset(attrs) |> Repo.insert() do
        {:ok, delivery} -> delivery
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  defp handle_delivery_response(
         {:ok, %Req.Response{status: status} = response},
         delivery,
         attempt
       )
       when status in 200..299 do
    mark_delivery(delivery, %{
      status: "delivered",
      attempts: attempt,
      response_status: status,
      response_body: response_body(response.body),
      error: nil,
      delivered_at: DateTime.utc_now()
    })

    touch_endpoint(delivery.endpoint, :success)
    :ok
  end

  defp handle_delivery_response(
         {:ok, %Req.Response{status: status} = response},
         delivery,
         attempt
       ) do
    mark_delivery(delivery, %{
      status: "failed",
      attempts: attempt,
      response_status: status,
      response_body: response_body(response.body),
      error: "HTTP #{status}"
    })

    touch_endpoint(delivery.endpoint, :failure)

    if retryable_status?(status) do
      {:error, {:http_status, status}}
    else
      {:cancel, {:http_status, status}}
    end
  end

  defp handle_delivery_response({:error, reason}, delivery, attempt) do
    mark_delivery(delivery, %{
      status: "failed",
      attempts: attempt,
      error: format_error(reason)
    })

    touch_endpoint(delivery.endpoint, :failure)
    {:error, reason}
  end

  defp mark_delivery(%OutboundDelivery{} = delivery, attrs) do
    Repo.with_tenant(delivery.tenant_id, fn ->
      delivery
      |> OutboundDelivery.changeset(attrs)
      |> Repo.update()
    end)
  end

  defp touch_endpoint(endpoint, outcome) do
    field =
      case outcome do
        :success -> :last_success_at
        :failure -> :last_failure_at
      end

    Repo.with_tenant(endpoint.tenant_id, fn ->
      endpoint
      |> Ecto.Changeset.change(%{field => DateTime.utc_now()})
      |> Repo.update()
    end)
  end

  defp event_body(delivery) do
    %{
      "id" => delivery.id,
      "type" => delivery.event_key,
      "created_at" => DateTime.to_iso8601(delivery.inserted_at),
      "tenant_id" => delivery.tenant_id,
      "idempotency_key" => delivery.event_id,
      "data" => delivery.payload
    }
  end

  defp standard_webhook_signature(secret, webhook_id, timestamp, body) do
    decoded_secret = decode_secret(secret)

    :crypto.mac(:hmac, :sha256, decoded_secret, "#{webhook_id}.#{timestamp}.#{body}")
    |> Base.encode64()
    |> then(&"v1,#{&1}")
  end

  defp decode_secret("whsec_" <> encoded), do: Base.decode64!(encoded, padding: false)

  defp generate_secret do
    "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32), padding: false)
  end

  defp response_body(body) when is_binary(body) do
    # A byte limit can split the final UTF-8 character, and endpoints may send
    # binary bodies. Persist only a valid text prefix to the diagnostic column.
    body =
      case :unicode.characters_to_binary(body) do
        text when is_binary(text) -> text
        {_invalid_or_incomplete, prefix, _rest} -> prefix
      end

    body |> String.replace(<<0>>, "") |> String.slice(0, 4_000)
  end

  defp response_body(body), do: body |> inspect() |> String.slice(0, 4_000)

  defp retryable_status?(status), do: status in [408, 429] or status >= 500

  defp format_error(%{__exception__: true} = error), do: Exception.message(error)
  defp format_error(error), do: inspect(error)
end
