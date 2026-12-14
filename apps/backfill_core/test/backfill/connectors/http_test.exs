# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.HTTPTest do
  use Backfill.DataCase, async: false

  import Backfill.TenantsFixtures

  alias Backfill.Connectors.{Descriptor, Error, HTTP}
  alias Backfill.Domains.Platform
  alias Backfill.Platform.{HttpAllowlist, TenantHttpBudget}
  alias Backfill.Secrets

  setup do
    original = Application.get_env(:backfill_core, HttpAllowlist, [])

    Application.put_env(:backfill_core, HttpAllowlist,
      resolver_fun: fn _host -> [{93, 184, 216, 34}] end
    )

    on_exit(fn -> Application.put_env(:backfill_core, HttpAllowlist, original) end)
    TenantHttpBudget.reset()

    tenant = tenant_fixture()
    key = "native_http_#{System.unique_integer([:positive])}"

    connection =
      Platform.create_connection!(
        %{
          connector: key,
          connection_id: "primary",
          label: "Native HTTP fixture",
          secret_ref: Ecto.UUID.generate()
        },
        tenant: tenant.id,
        authorize?: false
      )

    token = "private-provider-token-#{Ecto.UUID.generate()}"

    {:ok, secret} =
      Secrets.create_secret(%{
        tenant_id: tenant.id,
        connector: key,
        ref: connection.secret_ref,
        name: "api_token",
        encrypted_value: token
      })

    descriptor = %Descriptor{
      key: key,
      provider: key,
      name: "Native HTTP fixture",
      package: "native_http_fixture",
      version: "0.1.0",
      host_requirement: ">= 0.0.0",
      currency_capabilities: %{},
      auth: :api_token,
      secret_names: ["api_token"],
      http_origins: ["https://provider.example"]
    }

    %{
      tenant: tenant,
      connection: connection,
      descriptor: descriptor,
      token: token,
      secret: secret
    }
  end

  test "pins the allowed HTTPS host, injects scoped credentials and enforces host transport options",
       context do
    request =
      bind(context, fn options ->
        assert options[:url] == "https://93.184.216.34/records"
        assert options[:connect_options][:hostname] == "provider.example"

        assert options[:headers] |> Map.new() |> Map.fetch!("authorization") ==
                 "Bearer " <> context.token

        assert options[:params] == %{cursor: "next"}
        assert options[:receive_timeout] <= 30_000
        assert options[:retry] == false
        assert options[:redirect] == false
        {:ok, %{status: 200, headers: %{}, body: ~s({"data":[{"id":"one"}]})}}
      end)

    assert {:ok, %{body: %{"data" => [%{"id" => "one"}]}}} =
             request.(%{url: "https://provider.example/records", params: %{cursor: "next"}})
  end

  test "rejects undeclared origins, userinfo, schemes and connector-controlled auth or transport",
       context do
    request = bind(context, fn _options -> flunk("disallowed request reached transport") end)

    for input <- [
          %{url: "https://other.example/records"},
          %{url: "http://provider.example/records"},
          %{url: "https://token@provider.example/records"},
          %{url: "https://provider.example:444/records"},
          %{url: "https://provider.example/records", headers: [{"Authorization", "stolen"}]},
          %{url: "https://provider.example/records", headers: [{"Host", "internal"}]},
          %{url: "https://provider.example/records", plug: :fixture},
          %{url: "https://provider.example/records", method: :delete}
        ] do
      assert {:error, %Error{kind: :invalid_config}} = request.(input)
    end
  end

  test "preserves raw provider decimal precision before normalization with or without auth",
       context do
    for auth <- [:api_token, :none] do
      descriptor = %{context.descriptor | auth: auth}
      context = %{context | descriptor: descriptor}

      request =
        bind(context, fn _options ->
          {:ok,
           %{
             status: 200,
             headers: %{},
             body:
               ~s({"amount":9007199254740993.17,"fee":-0.01,"count":3,"nested":[{"rate":1.234567890123456789,"exponent":1.25e-7}]})
           }}
        end)

      assert {:ok, %{body: body}} = request.(%{url: "https://provider.example/records"})
      assert body["amount"] == "9007199254740993.17"
      assert body["fee"] == "-0.01"
      assert body["count"] == 3
      assert body["nested"] == [%{"rate" => "1.234567890123456789", "exponent" => "0.000000125"}]
    end
  end

  test "executes JSON requests through Req's fixture transport with bounded response decoding",
       context do
    request =
      bind(context, fn options ->
        Req.request(
          Keyword.put(options, :plug, fn conn ->
            assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer " <> context.token]
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            assert Jason.decode!(body) == %{"cursor" => "one"}
            Req.Test.json(conn, %{"next" => "two"})
          end)
        )
      end)

    assert {:ok, %{status: 200, body: %{"next" => "two"}}} =
             request.(%{
               method: :post,
               url: "https://provider.example/records",
               json: %{"cursor" => "one"}
             })
  end

  test "keeps extreme JSON exponents compact before connector validation", context do
    request =
      bind(context, fn _options ->
        {:ok, %{status: 200, headers: %{}, body: ~s({"large":1e1000,"small":1e-1000})}}
      end)

    assert {:ok, %{body: body}} = request.(%{url: "https://provider.example/records"})
    assert byte_size(body["large"]) < 32
    assert byte_size(body["small"]) < 32
    assert Decimal.equal?(Decimal.new(body["large"]), Decimal.new("1e1000"))
    assert Decimal.equal?(Decimal.new(body["small"]), Decimal.new("1e-1000"))
  end

  test "rejects private DNS targets before transport", context do
    Application.put_env(:backfill_core, HttpAllowlist,
      resolver_fun: fn _host -> [{127, 0, 0, 1}] end
    )

    request = bind(context, fn _options -> flunk("private target reached transport") end)

    assert {:error, %Error{kind: :invalid_config}} =
             request.(%{url: "https://provider.example/records"})
  end

  test "encodes provider array filters as repeated query keys through Req", context do
    request =
      bind(context, fn options ->
        Req.request(
          Keyword.put(options, :plug, fn conn ->
            assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer " <> context.token]

            assert Enum.sort(Enum.to_list(URI.query_decoder(conn.query_string))) ==
                     [{"cardId", "card 1"}, {"cardId", "card/2"}, {"limit", "999"}]

            Req.Test.json(conn, %{"transactions" => []})
          end)
        )
      end)

    assert {:ok, %{status: 200}} =
             request.(%{
               url: "https://provider.example/records",
               params: %{
                 "cardId" => ["card 1", "card/2"],
                 "limit" => 999,
                 "empty" => [],
                 "nil" => nil
               }
             })

    for params <- [%{"nested" => %{}}, %{"nested" => [["card"]]}, %{"bad" => [nil]}] do
      assert {:error, %Error{kind: :invalid_config}} =
               request.(%{url: "https://provider.example/records", params: params})
    end
  end

  test "rechecks persisted connection scope and active credential on every request", context do
    request = bind(context, fn _options -> {:ok, %{status: 200, headers: %{}, body: "ok"}} end)
    assert {:ok, _response} = request.(%{url: "https://provider.example/records"})
    {:ok, _secret} = Secrets.revoke_secret(context.secret)

    assert {:error, %Error{kind: :auth}} = request.(%{url: "https://provider.example/records"})
  end

  test "cannot resolve another tenant's secret ref or another connector's secret", context do
    other_tenant = tenant_fixture()

    {:ok, other_secret} =
      Secrets.create_secret(%{
        tenant_id: other_tenant.id,
        connector: context.connection.connector,
        ref: Ecto.UUID.generate(),
        name: "api_token",
        encrypted_value: "other-tenant-secret"
      })

    connection =
      Platform.update_connection!(context.connection, %{secret_ref: other_secret.ref},
        tenant: context.tenant.id,
        authorize?: false
      )

    request =
      bind(%{context | connection: connection}, fn _options -> flunk("foreign secret used") end)

    assert {:error, %Error{kind: :auth}} = request.(%{url: "https://provider.example/records"})

    {:ok, _secret} =
      Secrets.create_secret(%{
        tenant_id: context.tenant.id,
        connector: "unrelated_connector",
        ref: other_secret.ref,
        name: "api_token",
        encrypted_value: "other-connector-secret"
      })

    assert {:error, %Error{kind: :auth}} = request.(%{url: "https://provider.example/records"})
  end

  test "a disabled connection or expired deadline prevents an outbound request", context do
    expired =
      HTTP.bind(
        context.connection,
        context.descriptor,
        System.monotonic_time(:millisecond) - 1,
        transport: fn _options -> flunk("expired request reached transport") end
      )

    assert {:error, %Error{kind: :timeout}} = expired.(%{url: "https://provider.example/records"})

    request = bind(context, fn _options -> flunk("disabled connection reached transport") end)

    Platform.update_connection!(context.connection, %{enabled: false},
      tenant: context.tenant.id,
      authorize?: false
    )

    assert {:error, %Error{kind: :auth}} = request.(%{url: "https://provider.example/records"})
  end

  test "classifies provider failures without retaining provider bodies or transport errors",
       context do
    for {status, kind} <- [
          {401, :auth},
          {403, :auth},
          {429, :throttled},
          {503, :transient},
          {302, :invalid_payload},
          {400, :invalid_payload}
        ] do
      request =
        bind(context, fn _options ->
          {:ok, %{status: status, headers: %{"retry-after" => ["999999"]}, body: context.token}}
        end)

      assert {:error, %Error{kind: ^kind} = error} =
               request.(%{url: "https://provider.example/records"})

      refute inspect(error) =~ context.token
      if kind == :throttled, do: assert(error.retry_after_ms == 3_600_000)
    end

    request = bind(context, fn _options -> raise "transport included #{context.token}" end)

    assert {:error, %Error{kind: :transient} = error} =
             request.(%{url: "https://provider.example/records"})

    refute inspect(error) =~ context.token
  end

  test "redacts echoed credentials from successful response data", context do
    request =
      bind(context, fn _options ->
        {:ok,
         %{
           status: 200,
           headers: %{"x-debug" => [context.token]},
           body: Jason.encode!(%{echo: context.token})
         }}
      end)

    assert {:ok, %{body: %{"echo" => "[REDACTED]"}, headers: %{"x-debug" => ["[REDACTED]"]}}} =
             request.(%{url: "https://provider.example/records"})
  end

  test "a raw authorization header carries the token alone and still redacts echoes", context do
    descriptor = %{context.descriptor | auth_header: :raw}

    request =
      bind(%{context | descriptor: descriptor}, fn options ->
        assert options[:headers] |> Map.new() |> Map.fetch!("authorization") == context.token
        {:ok, %{status: 200, headers: %{}, body: Jason.encode!(%{echo: context.token})}}
      end)

    assert {:ok, %{body: %{"echo" => "[REDACTED]"}}} =
             request.(%{url: "https://provider.example/records"})
  end

  test "saved credential revisions and settings invalidate an already bound HTTP capability",
       context do
    request = bind(context, fn _options -> flunk("superseded connection reached transport") end)

    for attrs <- [
          %{config: %{"nativeCredentialRevision" => Ecto.UUID.generate()}},
          %{config: %{"settings" => %{"account_ids" => "changed-account"}}},
          %{sync_settings: %{"bank_transactions" => %{"enabled" => false}}}
        ] do
      Platform.update_connection!(
        context.connection,
        Map.merge(%{config: %{}, sync_settings: %{}}, attrs),
        tenant: context.tenant.id,
        authorize?: false
      )

      assert {:error, %Error{kind: :auth}} =
               request.(%{url: "https://provider.example/records"})
    end
  end

  test "supports credential-free connectors and bounds response size", context do
    descriptor = %{context.descriptor | auth: :none, secret_names: []}

    request =
      bind(%{context | descriptor: descriptor}, fn options ->
        refute List.keymember?(options[:headers], "authorization", 0)

        {:ok,
         %{
           status: 200,
           headers: %{},
           body: String.duplicate("a", HttpAllowlist.max_response_bytes() + 1)
         }}
      end)

    assert {:error, %Error{kind: :invalid_payload}} =
             request.(%{url: "https://provider.example/records"})
  end

  defp bind(context, transport) do
    HTTP.bind(
      context.connection,
      context.descriptor,
      System.monotonic_time(:millisecond) + 60_000,
      transport: transport
    )
  end
end
