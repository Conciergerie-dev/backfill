# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.HttpAllowlistTest do
  use ExUnit.Case, async: false

  alias Backfill.Platform.HttpAllowlist

  describe "validate!/2 — scheme enforcement" do
    test "allows HTTPS URLs" do
      # Uses real DNS resolution — api.stripe.com resolves to a public IP
      assert :ok =
               HttpAllowlist.validate!(
                 "https://api.stripe.com/v1/customers",
                 permissions_for("api.stripe.com")
               )
    end

    test "rejects HTTP URLs" do
      assert_raise RuntimeError, ~r/must use HTTPS/, fn ->
        HttpAllowlist.validate!("http://example.com/path", permissions_for("example.com"))
      end
    end

    test "rejects URLs without scheme" do
      assert_raise RuntimeError, ~r/missing scheme/, fn ->
        HttpAllowlist.validate!("example.com/path", permissions_for("example.com"))
      end
    end

    test "rejects URLs without host" do
      assert_raise RuntimeError, ~r/empty host/, fn ->
        HttpAllowlist.validate!("https:///path", %{"http" => ["https://example.com/*"]})
      end
    end
  end

  describe "validate!/2 — SSRF protection" do
    # These tests need real DNS resolution, so temporarily clear the test plug
    setup do
      original = Application.get_env(:backfill_core, HttpAllowlist, [])
      Application.put_env(:backfill_core, HttpAllowlist, [])
      on_exit(fn -> Application.put_env(:backfill_core, HttpAllowlist, original) end)
      :ok
    end

    test "rejects localhost" do
      assert_raise RuntimeError, ~r/private\/internal IP/, fn ->
        HttpAllowlist.validate!("https://localhost/path", permissions_for("localhost"))
      end
    end

    test "rejects 127.0.0.1" do
      assert_raise RuntimeError, ~r/private\/internal IP/, fn ->
        HttpAllowlist.validate!("https://127.0.0.1/path", permissions_for("127.0.0.1"))
      end
    end

    test "rejects carrier-grade NAT addresses" do
      assert_raise RuntimeError, ~r/private\/internal IP/, fn ->
        HttpAllowlist.validate!("https://100.64.0.1/path", permissions_for("100.64.0.1"))
      end
    end

    test "rejects benchmarking addresses" do
      assert_raise RuntimeError, ~r/private\/internal IP/, fn ->
        HttpAllowlist.validate!("https://198.19.0.1/path", permissions_for("198.19.0.1"))
      end
    end

    test "rejects multicast addresses" do
      assert_raise RuntimeError, ~r/private\/internal IP/, fn ->
        HttpAllowlist.validate!("https://224.0.0.1/path", permissions_for("224.0.0.1"))
      end
    end

    test "rejects IPv6 unique-local addresses" do
      assert_raise RuntimeError, ~r/private\/internal IP/, fn ->
        HttpAllowlist.validate!("https://[fc00::1]/path", %{"http" => ["https://[fc00::1]/*"]})
      end
    end

    test "rejects IPv6 documentation addresses" do
      assert_raise RuntimeError, ~r/private\/internal IP/, fn ->
        HttpAllowlist.validate!("https://[2001:db8::1]/path", %{
          "http" => ["https://[2001:db8::1]/*"]
        })
      end
    end

    test "rejects unresolvable hostname" do
      assert_raise RuntimeError, ~r/Could not resolve/, fn ->
        HttpAllowlist.validate!(
          "https://this-host-definitely-does-not-exist-xyz.invalid/path",
          permissions_for("this-host-definitely-does-not-exist-xyz.invalid")
        )
      end
    end

    test "pins request URL to a preflight-resolved public address" do
      Application.put_env(:backfill_core, HttpAllowlist,
        resolver_fun: fn "api.example.com" -> [{93, 184, 216, 34}] end
      )

      request =
        HttpAllowlist.prepare_request!(
          "https://api.example.com/v1/customers?limit=1",
          permissions_for("api.example.com")
        )

      assert request.url == "https://93.184.216.34/v1/customers?limit=1"
      assert request.connect_options[:hostname] == "api.example.com"
    end

    test "rejects rebinding candidates when any resolved address is internal" do
      Application.put_env(:backfill_core, HttpAllowlist,
        resolver_fun: fn "api.example.com" -> [{93, 184, 216, 34}, {127, 0, 0, 1}] end
      )

      assert_raise RuntimeError, ~r/private\/internal IP/, fn ->
        HttpAllowlist.prepare_request!(
          "https://api.example.com/v1/customers",
          permissions_for("api.example.com")
        )
      end
    end
  end

  describe "validate!/2 — permission pattern matching" do
    test "matches exact host with wildcard path" do
      perms = %{"http" => ["https://api.stripe.com/*"]}
      assert :ok = HttpAllowlist.validate!("https://api.stripe.com/v1/customers", perms)
    end

    test "rejects non-matching host" do
      perms = %{"http" => ["https://api.stripe.com/*"]}

      assert_raise RuntimeError, ~r/not allowed by permissions/, fn ->
        HttpAllowlist.validate!("https://evil.com/path", perms)
      end
    end

    test "matches with exact path" do
      perms = %{"http" => ["https://api.stripe.com/v1/customers"]}
      assert :ok = HttpAllowlist.validate!("https://api.stripe.com/v1/customers", perms)
    end

    test "rejects non-matching path when no wildcard" do
      perms = %{"http" => ["https://api.stripe.com/v1/customers"]}

      assert_raise RuntimeError, ~r/not allowed by permissions/, fn ->
        HttpAllowlist.validate!("https://api.stripe.com/v1/charges", perms)
      end
    end

    test "rejects when no http permissions" do
      perms = %{"entities" => %{"Invoice" => ["read", "write"]}}

      assert_raise RuntimeError, ~r/not allowed by permissions/, fn ->
        HttpAllowlist.validate!("https://api.stripe.com/v1/customers", perms)
      end
    end

    test "rejects wildcard host permission patterns" do
      perms = %{"http" => ["https://*/*"]}

      assert_raise RuntimeError, ~r/not allowed by permissions/, fn ->
        HttpAllowlist.validate!("https://api.stripe.com/v1/customers", perms)
      end
    end

    test "allows wildcard hosts only beneath their fixed path prefix" do
      perms = %{"http" => ["https://*/wp-json/wc/v3/*"]}

      assert :ok =
               HttpAllowlist.validate!(
                 "https://store.example.com/wp-json/wc/v3/orders",
                 perms
               )

      assert_raise RuntimeError, ~r/not allowed by permissions/, fn ->
        HttpAllowlist.validate!("https://store.example.com/admin/users", perms)
      end
    end

    test "matches a strict wildcard subdomain suffix and pins the real host" do
      original = Application.get_env(:backfill_core, HttpAllowlist, [])

      Application.put_env(:backfill_core, HttpAllowlist,
        resolver_fun: fn "acme.retail.lightspeed.app" -> [{93, 184, 216, 34}] end
      )

      on_exit(fn -> Application.put_env(:backfill_core, HttpAllowlist, original) end)

      request =
        HttpAllowlist.prepare_request!(
          "https://acme.retail.lightspeed.app/api/2026-07/sales",
          %{"http" => ["https://*.retail.lightspeed.app/*"]}
        )

      assert request.url == "https://93.184.216.34/api/2026-07/sales"
      assert request.connect_options[:hostname] == "acme.retail.lightspeed.app"
    end

    test "wildcard subdomain suffix does not match the apex or lookalike hosts" do
      original = Application.get_env(:backfill_core, HttpAllowlist, [])

      Application.put_env(:backfill_core, HttpAllowlist,
        resolver_fun: fn _host -> [{93, 184, 216, 34}] end
      )

      on_exit(fn -> Application.put_env(:backfill_core, HttpAllowlist, original) end)

      permissions = %{"http" => ["https://*.retail.lightspeed.app/*"]}

      for url <- [
            "https://retail.lightspeed.app/api/2026-07/sales",
            "https://acme.retail.lightspeed.app.evil.example/api/2026-07/sales"
          ] do
        assert_raise RuntimeError, ~r/not allowed by permissions/, fn ->
          HttpAllowlist.prepare_request!(url, permissions)
        end
      end
    end

    test "matches any of multiple patterns" do
      perms = %{"http" => ["https://api.stripe.com/*", "https://hooks.slack.com/*"]}
      assert :ok = HttpAllowlist.validate!("https://hooks.slack.com/webhook", perms)
    end

    test "requires default port when pattern omits an explicit port" do
      perms = %{"http" => ["https://api.stripe.com/*"]}

      assert_raise RuntimeError, ~r/not allowed by permissions/, fn ->
        HttpAllowlist.validate!("https://api.stripe.com:9200/v1/customers", perms)
      end
    end

    test "allows explicit ports only when the pattern includes the same port" do
      perms = %{"http" => ["https://api.stripe.com:8443/*"]}

      assert :ok = HttpAllowlist.validate!("https://api.stripe.com:8443/v1/customers", perms)

      assert_raise RuntimeError, ~r/not allowed by permissions/, fn ->
        HttpAllowlist.validate!("https://api.stripe.com/v1/customers", perms)
      end
    end

    test "bounds wildcard paths to path segments" do
      perms = %{"http" => ["https://api.stripe.com/v1/*"]}

      assert :ok = HttpAllowlist.validate!("https://api.stripe.com/v1/customers", perms)

      assert_raise RuntimeError, ~r/not allowed by permissions/, fn ->
        HttpAllowlist.validate!("https://api.stripe.com/v1beta/customers", perms)
      end
    end

    test "normalizes dot segments before matching paths" do
      perms = %{"http" => ["https://api.stripe.com/v1/*"]}

      assert_raise RuntimeError, ~r/not allowed by permissions/, fn ->
        HttpAllowlist.validate!("https://api.stripe.com/v1/../admin", perms)
      end
    end
  end

  describe "sanitize_headers/1" do
    test "strips blocked headers" do
      headers = %{
        "Host" => "evil.com",
        "X-Forwarded-For" => "1.2.3.4",
        "X-Real-Ip" => "5.6.7.8",
        "X-Execution-Id" => "abc",
        "Authorization" => "Bearer tok_123",
        "Content-Type" => "application/json"
      }

      result = HttpAllowlist.sanitize_headers(headers)

      refute Map.has_key?(result, "Host")
      refute Map.has_key?(result, "X-Forwarded-For")
      refute Map.has_key?(result, "X-Real-Ip")
      refute Map.has_key?(result, "X-Execution-Id")
      assert result["Authorization"] == "Bearer tok_123"
      assert result["Content-Type"] == "application/json"
    end

    test "handles nil input" do
      assert %{} = HttpAllowlist.sanitize_headers(nil)
    end

    test "handles empty map" do
      assert %{} = HttpAllowlist.sanitize_headers(%{})
    end
  end

  describe "max_request_bytes/0" do
    test "returns 10MB" do
      assert HttpAllowlist.max_request_bytes() == 10_485_760
    end
  end

  describe "max_response_bytes/0" do
    test "returns 5MB" do
      assert HttpAllowlist.max_response_bytes() == 5_242_880
    end
  end

  defp permissions_for(host), do: %{"http" => ["https://#{host}/*"]}
end
