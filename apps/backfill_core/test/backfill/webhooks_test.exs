# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.WebhooksTest do
  use Backfill.DataCase, async: false

  alias Backfill.Platform.HttpAllowlist
  alias Backfill.Webhooks
  alias Backfill.Webhooks.OutboundDelivery
  alias Ecto.Changeset

  import Backfill.TenantsFixtures
  import Ecto.Query

  setup do
    tenant = tenant_fixture()
    Repo.put_tenant(tenant.id)

    {:ok, tenant: tenant}
  end

  test "creates and lists outbound endpoints without exposing full secret", %{tenant: tenant} do
    assert {:ok, endpoint, secret} =
             Webhooks.create_endpoint(tenant.id, %{
               "url" => "https://example.com/webhooks",
               "description" => "Ledger events",
               "event_types" => ["journal_entry.posted"]
             })

    assert endpoint.url == "https://example.com/webhooks"
    assert endpoint.event_types == ["journal_entry.posted"]
    assert endpoint.secret_prefix == String.slice(secret, 0, 14) <> "..."
    assert String.starts_with?(secret, "whsec_")

    assert {[listed_endpoint], 1} = Webhooks.list_endpoints(tenant.id, %{limit: 10, offset: 0})
    assert listed_endpoint.id == endpoint.id
    assert listed_endpoint.secret_prefix == endpoint.secret_prefix
  end

  test "stores outbound endpoint secret encrypted while loading plaintext for signing", %{
    tenant: tenant
  } do
    {:ok, delivery, secret} = create_delivery!(tenant)

    raw_secret =
      Repo.with_tenant(tenant.id, fn ->
        Repo.one(
          from(endpoint in "outbound_webhook_endpoints",
            where:
              field(endpoint, :tenant_id) == type(^tenant.id, :binary_id) and
                field(endpoint, :id) == type(^delivery.endpoint_id, :binary_id),
            select: field(endpoint, :secret)
          )
        )
      end)

    assert is_binary(raw_secret)
    refute raw_secret == secret
    refute match?(<<"whsec_", _rest::binary>>, raw_secret)

    loaded_delivery = Webhooks.get_delivery_with_endpoint(tenant.id, delivery.id)
    assert loaded_delivery.endpoint.secret == secret

    {:ok, capture} = Agent.start_link(fn -> nil end)

    request_fun = fn url, opts ->
      Agent.update(capture, fn _state -> {url, opts} end)
      {:ok, %Req.Response{status: 200, body: "accepted"}}
    end

    assert :ok = Webhooks.deliver(loaded_delivery, 1, request_fun)

    {_url, opts} = Agent.get(capture, & &1)
    headers = Map.new(opts[:headers])
    assert headers["webhook-signature"] == expected_signature(secret, headers, opts[:body])
  end

  test "rejects insecure URLs and unsupported event types", %{tenant: tenant} do
    assert {:error, changeset} =
             Webhooks.create_endpoint(tenant.id, %{
               "url" => "http://example.com/webhooks",
               "event_types" => ["missing.event"]
             })

    assert %{url: ["must be an HTTPS URL"], event_types: [_message]} = errors_on(changeset)
  end

  test "rejects outbound endpoint URLs to internal hosts", %{tenant: tenant} do
    for url <- [
          "https://localhost/webhooks",
          "https://127.0.0.1/webhooks",
          "https://10.0.0.5/webhooks",
          "https://169.254.169.254/latest/meta-data"
        ] do
      assert {:error, changeset} =
               Webhooks.create_endpoint(tenant.id, %{
                 "url" => url,
                 "event_types" => ["journal_entry.posted"]
               })

      assert %{url: [message | _]} = errors_on(changeset)
      assert message =~ "private/internal IP"
    end
  end

  test "allows endpoint creation when DNS is temporarily unresolved", %{tenant: tenant} do
    original = Application.get_env(:backfill_core, HttpAllowlist, [])

    Application.put_env(:backfill_core, HttpAllowlist,
      resolver_fun: fn "pending-dns.example" -> [] end
    )

    on_exit(fn -> Application.put_env(:backfill_core, HttpAllowlist, original) end)

    assert {:ok, endpoint, _secret} =
             Webhooks.create_endpoint(tenant.id, %{
               "url" => "https://pending-dns.example/webhooks",
               "event_types" => ["journal_entry.posted"]
             })

    assert endpoint.url == "https://pending-dns.example/webhooks"
  end

  test "dispatch_event creates one delivery per subscribed endpoint", %{tenant: tenant} do
    {:ok, matching_endpoint, _secret} =
      Webhooks.create_endpoint(tenant.id, %{
        "url" => "https://example.com/journal-events",
        "event_types" => ["journal_entry.posted"]
      })

    {:ok, _other_endpoint, _secret} =
      Webhooks.create_endpoint(tenant.id, %{
        "url" => "https://example.com/canonical-events",
        "event_types" => ["canonical_version.created"]
      })

    {:ok, tracker} = start_delivery_job_tracker()
    payload = %{"journal_entry_id" => Ecto.UUID.generate()}
    event_id = "journal_entry:#{payload["journal_entry_id"]}"

    assert {:ok, 1} =
             Webhooks.dispatch_event(
               tenant.id,
               "journal_entry.posted",
               payload,
               event_id,
               insert_fun: delivery_job_tracker_insert_fun(tracker)
             )

    assert [%{args: %{"delivery_id" => delivery_id, "tenant_id" => tenant_id}}] =
             delivery_job_tracker_jobs(tracker)

    assert tenant_id == tenant.id

    delivery = Webhooks.get_delivery_with_endpoint(tenant.id, delivery_id)
    assert delivery.endpoint_id == matching_endpoint.id
    assert delivery.event_id == event_id
    assert delivery.event_key == "journal_entry.posted"
    assert delivery.payload == payload
    assert delivery.status == "queued"

    assert {:ok, 0} =
             Webhooks.dispatch_event(
               tenant.id,
               "journal_entry.posted",
               payload,
               event_id,
               insert_fun: delivery_job_tracker_insert_fun(tracker)
             )

    assert length(delivery_job_tracker_jobs(tracker)) == 1
  end

  test "deliver signs the payload and marks successful deliveries", %{tenant: tenant} do
    {:ok, delivery, secret} = create_delivery!(tenant)
    {:ok, capture} = Agent.start_link(fn -> nil end)

    request_fun = fn url, opts ->
      Agent.update(capture, fn _state -> {url, opts} end)
      {:ok, %Req.Response{status: 200, body: "accepted"}}
    end

    assert :ok = Webhooks.deliver(delivery, 1, request_fun)

    {url, opts} = Agent.get(capture, & &1)
    headers = Map.new(opts[:headers])
    body = Jason.decode!(opts[:body])

    assert url == "https://example.com/webhooks"
    assert opts[:redirect] == false
    assert headers["content-type"] == "application/json"
    assert headers["webhook-id"] == delivery.id
    assert headers["webhook-timestamp"]
    assert body["id"] == delivery.id
    assert body["type"] == "journal_entry.posted"
    assert body["tenant_id"] == tenant.id
    assert body["idempotency_key"] == delivery.event_id
    assert body["data"] == delivery.payload
    assert headers["webhook-signature"] == expected_signature(secret, headers, opts[:body])

    updated_delivery = get_delivery!(tenant.id, delivery.id)
    assert updated_delivery.status == "delivered"
    assert updated_delivery.attempts == 1
    assert updated_delivery.response_status == 200
    assert updated_delivery.response_body == "accepted"
    assert updated_delivery.delivered_at
  end

  test "deliver fails blocked endpoint URLs without performing outbound request", %{
    tenant: tenant
  } do
    {:ok, delivery, _secret} = create_delivery!(tenant)
    delivery = %{delivery | endpoint: %{delivery.endpoint | url: "https://169.254.169.254"}}

    request_fun = fn _url, _opts ->
      flunk("outbound request should not be performed for a blocked webhook endpoint")
    end

    assert {:error, %RuntimeError{message: message}} = Webhooks.deliver(delivery, 1, request_fun)
    assert message =~ "private/internal IP"

    updated_delivery = get_delivery!(tenant.id, delivery.id)
    assert updated_delivery.status == "failed"
    assert updated_delivery.attempts == 1
    assert updated_delivery.error =~ "private/internal IP"
  end

  test "deliver distinguishes retryable and terminal HTTP failures", %{tenant: tenant} do
    {:ok, retryable_delivery, _secret} =
      create_delivery!(tenant, event_id: "journal_entry:retryable")

    retryable_request = fn _url, _opts ->
      {:ok, %Req.Response{status: 503, body: "temporarily unavailable"}}
    end

    assert {:error, {:http_status, 503}} =
             Webhooks.deliver(retryable_delivery, 2, retryable_request)

    retryable_delivery = get_delivery!(tenant.id, retryable_delivery.id)
    assert retryable_delivery.status == "failed"
    assert retryable_delivery.attempts == 2
    assert retryable_delivery.response_status == 503
    assert retryable_delivery.response_body == "temporarily unavailable"

    {:ok, terminal_delivery, _secret} =
      create_delivery!(
        tenant,
        event_id: "canonical_version:terminal",
        event_key: "canonical_version.created"
      )

    terminal_request = fn _url, _opts ->
      {:ok, %Req.Response{status: 400, body: %{"error" => "bad request"}}}
    end

    assert {:cancel, {:http_status, 400}} =
             Webhooks.deliver(terminal_delivery, 3, terminal_request)

    terminal_delivery = get_delivery!(tenant.id, terminal_delivery.id)
    assert terminal_delivery.status == "failed"
    assert terminal_delivery.attempts == 3
    assert terminal_delivery.response_status == 400
    assert terminal_delivery.response_body =~ "bad request"
  end

  for {status, expected} <- [
        {200, :ok},
        {400, {:cancel, {:http_status, 400}}},
        {503, {:error, {:http_status, 503}}}
      ] do
    @response_status status
    @expected_delivery_result expected

    test "bounded HTTP delivery preserves small #{@response_status} responses", %{tenant: tenant} do
      body = ~s({"message":"webhook result"})
      stub_webhook_response(@response_status, body, [{"content-type", "application/json"}])
      {:ok, delivery, _secret} = create_delivery!(tenant)

      assert Webhooks.deliver(delivery, 1) == @expected_delivery_result
      updated = get_delivery!(tenant.id, delivery.id)
      assert updated.response_status == @response_status
      assert updated.response_body == body
    end

    test "bounded HTTP delivery caps oversized #{@response_status} responses without changing status handling",
         %{tenant: tenant} do
      stub_webhook_response(@response_status, String.duplicate("a", 65_536))
      {:ok, delivery, _secret} = create_delivery!(tenant)

      request = fn url, options ->
        assert options[:raw]
        refute options[:compressed]
        refute options[:decode_body]
        assert {:ok, response} = Req.post(url, options)
        assert byte_size(response.body) == 16_384
        {:ok, response}
      end

      assert Webhooks.deliver(delivery, 1, request) == @expected_delivery_result
      updated = get_delivery!(tenant.id, delivery.id)
      assert updated.response_status == @response_status
      assert updated.response_body == String.duplicate("a", 4_000)
    end
  end

  test "does not expand compressed webhook responses", %{tenant: tenant} do
    expanded = String.duplicate("large diagnostic response", 10_000)
    compressed = :zlib.gzip(expanded)
    stub_webhook_response(200, compressed, [{"content-encoding", "gzip"}])
    {:ok, delivery, _secret} = create_delivery!(tenant)

    request = fn url, options ->
      assert {:ok, response} = Req.post(url, options)
      assert response.body == compressed
      {:ok, response}
    end

    assert :ok = Webhooks.deliver(delivery, 1, request)
    stored = get_delivery!(tenant.id, delivery.id).response_body
    assert byte_size(stored) <= 4_000
    refute stored == expanded
  end

  test "stores valid diagnostics when the byte cap splits UTF-8 or the response contains NUL", %{
    tenant: tenant
  } do
    body = "accepted" <> <<0>> <> String.duplicate("a", 16_374) <> "€"
    stub_webhook_response(200, body)
    {:ok, delivery, _secret} = create_delivery!(tenant)

    assert :ok = Webhooks.deliver(delivery, 1)
    stored = get_delivery!(tenant.id, delivery.id).response_body
    assert String.valid?(stored)
    refute String.contains?(stored, <<0>>)
    assert String.starts_with?(stored, "accepted")
  end

  defp stub_webhook_response(status, body, headers \\ []) do
    original = Application.get_env(:backfill_core, HttpAllowlist, [])

    request_options =
      original
      |> Keyword.get(:req_options, [])
      |> Keyword.merge(
        retry: false,
        plug: fn conn ->
          conn
          |> Plug.Conn.merge_resp_headers(headers)
          |> Plug.Conn.send_resp(status, body)
        end
      )

    Application.put_env(
      :backfill_core,
      HttpAllowlist,
      Keyword.put(original, :req_options, request_options)
    )

    on_exit(fn -> Application.put_env(:backfill_core, HttpAllowlist, original) end)
  end

  defp create_delivery!(tenant, opts \\ []) do
    event_id = Keyword.get(opts, :event_id, "journal_entry:#{Ecto.UUID.generate()}")
    event_key = Keyword.get(opts, :event_key, "journal_entry.posted")

    {:ok, _endpoint, secret} =
      Webhooks.create_endpoint(tenant.id, %{
        "url" => "https://example.com/webhooks",
        "event_types" => [event_key]
      })

    {:ok, tracker} = start_delivery_job_tracker()

    assert {:ok, 1} =
             Webhooks.dispatch_event(
               tenant.id,
               event_key,
               %{"event_id" => event_id},
               event_id,
               insert_fun: delivery_job_tracker_insert_fun(tracker)
             )

    [%{args: %{"delivery_id" => delivery_id}}] = delivery_job_tracker_jobs(tracker)

    {:ok, Webhooks.get_delivery_with_endpoint(tenant.id, delivery_id), secret}
  end

  defp get_delivery!(tenant_id, delivery_id) do
    Repo.with_tenant(tenant_id, fn -> Repo.get!(OutboundDelivery, delivery_id) end)
  end

  defp expected_signature(secret, headers, body) do
    "whsec_" <> encoded_secret = secret
    decoded_secret = Base.decode64!(encoded_secret, padding: false)
    signed_payload = "#{headers["webhook-id"]}.#{headers["webhook-timestamp"]}.#{body}"
    signature = :crypto.mac(:hmac, :sha256, decoded_secret, signed_payload) |> Base.encode64()

    "v1,#{signature}"
  end

  defp start_delivery_job_tracker do
    Agent.start_link(fn -> [] end)
  end

  defp delivery_job_tracker_insert_fun(tracker) do
    fn changeset ->
      args =
        changeset
        |> Changeset.get_field(:args)
        |> Map.new(fn {key, value} -> {to_string(key), value} end)

      key = {args["tenant_id"], args["delivery_id"]}

      Agent.get_and_update(tracker, &track_delivery_job(&1, key, args))
    end
  end

  defp track_delivery_job(jobs, key, args) do
    if Enum.any?(jobs, &(&1.key == key)) do
      {{:ok, %{conflict?: true, args: args}}, jobs}
    else
      job = %{key: key, args: args}
      {{:ok, %{conflict?: false, args: args}}, [job | jobs]}
    end
  end

  defp delivery_job_tracker_jobs(tracker) do
    Agent.get(tracker, fn jobs -> Enum.reverse(jobs) end)
  end
end
