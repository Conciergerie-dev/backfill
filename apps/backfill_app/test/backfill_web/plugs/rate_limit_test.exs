# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.RateLimitTest do
  use ExUnit.Case, async: false

  alias BackfillWeb.Plugs.RateLimit

  describe "init/1" do
    test "returns defaults when no options given" do
      assert %{max: 5, window_ms: 60_000} = RateLimit.init([])
    end

    test "accepts custom max" do
      assert %{max: 20} = RateLimit.init(max: 20)
    end

    test "accepts custom window_ms" do
      assert %{window_ms: 30_000} = RateLimit.init(window_ms: 30_000)
    end

    test "accepts both options" do
      assert %{max: 10, window_ms: 120_000} = RateLimit.init(max: 10, window_ms: 120_000)
    end

    test "accepts a custom bucket" do
      assert %{bucket: "custom_bucket"} = RateLimit.init(bucket: "custom_bucket")
    end

    test "accepts a key mode" do
      assert %{key_by: :api_client} = RateLimit.init(key_by: :api_client)
    end
  end

  describe "call/2" do
    setup do
      for pool <- [:auth, :api_pre_auth, :api_client],
          do: :ets.delete_all_objects(RateLimit.Counters.table(pool))

      path = "/test-#{System.unique_integer([:positive])}"
      opts = RateLimit.init(max: 3, window_ms: 60_000)
      %{path: path, opts: opts}
    end

    test "allows requests under the limit", %{path: path, opts: opts} do
      conn = build_conn(path)
      result = RateLimit.call(conn, opts)
      refute result.halted
    end

    test "returns 429 after exceeding limit", %{path: path, opts: opts} do
      for _ <- 1..3 do
        conn = build_conn(path)
        RateLimit.call(conn, opts)
      end

      conn = build_conn(path)
      result = RateLimit.call(conn, opts)

      assert result.status == 429
      assert result.halted
    end

    test "includes retry-after header on 429", %{path: path, opts: opts} do
      for _ <- 1..3, do: RateLimit.call(build_conn(path), opts)

      result = RateLimit.call(build_conn(path), opts)
      [retry_after] = Plug.Conn.get_resp_header(result, "retry-after")
      assert retry_after == "60"
    end

    test "the default bucket is stable across paths", %{opts: opts} do
      path_a = "/path-a-#{System.unique_integer([:positive])}"
      path_b = "/path-b-#{System.unique_integer([:positive])}"

      for _ <- 1..3, do: RateLimit.call(build_conn(path_a), opts)

      result_a = RateLimit.call(build_conn(path_a), opts)
      assert result_a.status == 429

      result_b = RateLimit.call(build_conn(path_b), opts)
      assert result_b.status == 429
    end

    test "path-independent buckets limit path-varying scans from the same IP" do
      opts =
        RateLimit.init(
          max: 3,
          window_ms: 60_000,
          bucket: "coarse-#{System.unique_integer([:positive])}"
        )

      for index <- 1..3 do
        RateLimit.call(build_conn("/scan-#{index}"), opts)
      end

      result = RateLimit.call(build_conn("/scan-4"), opts)
      assert result.status == 429
      assert result.halted
    end

    test "different buckets have independent limits", %{path: path} do
      opts_a = RateLimit.init(max: 1, window_ms: 60_000, bucket: "a")
      opts_b = RateLimit.init(max: 1, window_ms: 60_000, bucket: "b")

      RateLimit.call(build_conn(path), opts_a)

      assert RateLimit.call(build_conn(path), opts_a).status == 429
      refute RateLimit.call(build_conn(path), opts_b).halted
    end

    test "different IPs have independent limits", %{path: path, opts: opts} do
      for _ <- 1..3, do: RateLimit.call(build_conn(path, "1.2.3.4"), opts)

      # IP 1.2.3.4 should be rate limited
      result_a = RateLimit.call(build_conn(path, "1.2.3.4"), opts)
      assert result_a.status == 429

      # IP 5.6.7.8 should still be fine
      result_b = RateLimit.call(build_conn(path, "5.6.7.8"), opts)
      refute result_b.halted
    end

    test "ignores X-Forwarded-For from untrusted direct clients", %{path: path, opts: opts} do
      for _ <- 1..3 do
        conn =
          build_conn(path, "198.51.100.10")
          |> Plug.Conn.put_req_header(
            "x-forwarded-for",
            "10.0.0.#{System.unique_integer([:positive])}"
          )

        RateLimit.call(conn, opts)
      end

      conn =
        build_conn(path, "198.51.100.10")
        |> Plug.Conn.put_req_header("x-forwarded-for", "203.0.113.200")

      result = RateLimit.call(conn, opts)
      assert result.status == 429
    end

    test "uses the nearest untrusted forwarded address behind a trusted proxy", %{
      path: path,
      opts: opts
    } do
      for suffix <- 1..3 do
        conn =
          build_conn(path, "10.0.0.10")
          |> Plug.Conn.put_req_header(
            "x-forwarded-for",
            "198.51.100.#{suffix}, 203.0.113.10"
          )

        RateLimit.call(conn, opts)
      end

      same_client =
        build_conn(path, "10.0.0.10")
        |> Plug.Conn.put_req_header("x-forwarded-for", "198.51.100.200, 203.0.113.10")

      different_client =
        build_conn(path, "10.0.0.10")
        |> Plug.Conn.put_req_header("x-forwarded-for", "198.51.100.200, 203.0.113.20")

      assert RateLimit.call(same_client, opts).status == 429
      refute RateLimit.call(different_client, opts).halted
    end

    test "uses forwarded address when trusted proxy arrives as IPv4-mapped IPv6", %{
      path: path,
      opts: opts
    } do
      mapped_proxy_ip = {0, 0, 0, 0, 0, 0xFFFF, 2560, 10}

      for suffix <- 1..3 do
        conn =
          build_conn(path, mapped_proxy_ip)
          |> Plug.Conn.put_req_header(
            "x-forwarded-for",
            "198.51.100.#{suffix}, 203.0.113.10"
          )

        RateLimit.call(conn, opts)
      end

      same_client =
        build_conn(path, mapped_proxy_ip)
        |> Plug.Conn.put_req_header("x-forwarded-for", "198.51.100.200, 203.0.113.10")

      different_client =
        build_conn(path, mapped_proxy_ip)
        |> Plug.Conn.put_req_header("x-forwarded-for", "198.51.100.200, 203.0.113.20")

      assert RateLimit.call(same_client, opts).status == 429
      refute RateLimit.call(different_client, opts).halted
    end

    test "blank configured trusted proxy CIDRs fall back to defaults" do
      original = Application.get_env(:backfill_app, :trusted_proxy_cidrs)
      Application.put_env(:backfill_app, :trusted_proxy_cidrs, "")

      on_exit(fn ->
        if is_nil(original) do
          Application.delete_env(:backfill_app, :trusted_proxy_cidrs)
        else
          Application.put_env(:backfill_app, :trusted_proxy_cidrs, original)
        end
      end)

      path = "/blank-cidrs-#{System.unique_integer([:positive])}"
      opts = RateLimit.init(max: 3, window_ms: 60_000)

      for suffix <- 1..3 do
        conn =
          build_conn(path, "10.0.0.10")
          |> Plug.Conn.put_req_header(
            "x-forwarded-for",
            "198.51.100.#{suffix}, 203.0.113.10"
          )

        RateLimit.call(conn, opts)
      end

      same_client =
        build_conn(path, "10.0.0.10")
        |> Plug.Conn.put_req_header("x-forwarded-for", "198.51.100.200, 203.0.113.10")

      assert RateLimit.call(same_client, opts).status == 429
    end

    test "invalid configured trusted proxy CIDRs fall back to defaults" do
      original = Application.get_env(:backfill_app, :trusted_proxy_cidrs)
      Application.put_env(:backfill_app, :trusted_proxy_cidrs, "10.0.0/8,not-a-cidr")

      on_exit(fn ->
        if is_nil(original) do
          Application.delete_env(:backfill_app, :trusted_proxy_cidrs)
        else
          Application.put_env(:backfill_app, :trusted_proxy_cidrs, original)
        end
      end)

      path = "/invalid-cidrs-#{System.unique_integer([:positive])}"
      opts = RateLimit.init(max: 3, window_ms: 60_000)

      for suffix <- 1..3 do
        conn =
          build_conn(path, "10.0.0.10")
          |> Plug.Conn.put_req_header(
            "x-forwarded-for",
            "198.51.100.#{suffix}, 203.0.113.10"
          )

        RateLimit.call(conn, opts)
      end

      same_client =
        build_conn(path, "10.0.0.10")
        |> Plug.Conn.put_req_header("x-forwarded-for", "198.51.100.200, 203.0.113.10")

      assert RateLimit.call(same_client, opts).status == 429
    end

    test "falls back to the proxy address when forwarded chain is malformed", %{
      path: path,
      opts: opts
    } do
      for suffix <- 1..3 do
        conn =
          build_conn(path, "10.0.0.10")
          |> Plug.Conn.put_req_header(
            "x-forwarded-for",
            "1.1.1.#{suffix}, not-an-ip"
          )

        RateLimit.call(conn, opts)
      end

      conn =
        build_conn(path, "10.0.0.10")
        |> Plug.Conn.put_req_header("x-forwarded-for", "1.1.1.200, not-an-ip")

      assert RateLimit.call(conn, opts).status == 429
    end

    test "429 response body contains error message", %{path: path, opts: opts} do
      for _ <- 1..3, do: RateLimit.call(build_conn(path), opts)

      result = RateLimit.call(build_conn(path), opts)

      assert %{
               "status" => "error",
               "code" => "rate_limited",
               "message" => "Too many requests. Please try again later."
             } = Jason.decode!(result.resp_body)
    end

    test "429 response includes request id when present", %{path: path, opts: opts} do
      for _ <- 1..3, do: RateLimit.call(build_conn(path), opts)

      result =
        path
        |> build_conn()
        |> Plug.Conn.put_resp_header("x-request-id", "req_test_123")
        |> RateLimit.call(opts)

      assert Jason.decode!(result.resp_body)["request_id"] == "req_test_123"
    end

    test "can key limits by authenticated API client" do
      opts =
        RateLimit.init(
          max: 2,
          window_ms: 60_000,
          key_by: :api_client,
          bucket: "api-client-test-#{System.unique_integer([:positive])}"
        )

      for _ <- 1..2 do
        "/shared"
        |> build_conn()
        |> Plug.Conn.assign(:api_client, %{id: "client-a"})
        |> RateLimit.call(opts)
      end

      limited =
        "/shared"
        |> build_conn()
        |> Plug.Conn.assign(:api_client, %{id: "client-a"})
        |> RateLimit.call(opts)

      allowed =
        "/shared"
        |> build_conn()
        |> Plug.Conn.assign(:api_client, %{id: "client-b"})
        |> RateLimit.call(opts)

      assert limited.status == 429
      refute allowed.halted
    end

    test "expired entries do not count against limit" do
      path = "/expire-#{System.unique_integer([:positive])}"
      opts = RateLimit.init(max: 2, window_ms: 100)

      for _ <- 1..2, do: RateLimit.call(build_conn(path), opts)

      Process.sleep(105)

      result = RateLimit.call(build_conn(path), opts)
      refute result.halted
    end

    test "short-window checks do not purge longer-window limiter keys" do
      long_key = {:long_window, "hash-#{System.unique_integer([:positive])}"}
      short_key = {:auth, "path-#{System.unique_integer([:positive])}"}

      for _ <- 1..3, do: assert(:ok = RateLimit.check(long_key, 3, 300_000))

      Process.sleep(5)
      assert :ok = RateLimit.check(short_key, 10, 100)
      assert {:error, :rate_limited} = RateLimit.check(long_key, 3, 300_000)
    end

    test "at capacity, live counters keep their limits and expired capacity is reclaimed on admission" do
      assert :ok = RateLimit.check(:existing, 2, 60_000, max_entries: 1)
      assert {:error, :rate_limited} = RateLimit.check(:new, 2, 60_000, max_entries: 1)
      assert :ok = RateLimit.check(:existing, 2, 60_000, max_entries: 1)
      assert {:error, :rate_limited} = RateLimit.check(:existing, 2, 60_000, max_entries: 1)

      table = RateLimit.Counters.table(:auth)

      assert :expired =
               RateLimit.Counters.admit(table, :stale, System.monotonic_time(:millisecond) - 1, 2)

      assert 1 =
               RateLimit.Counters.admit(
                 table,
                 :short,
                 System.monotonic_time(:millisecond) + 100,
                 2
               )

      Process.sleep(105)
      assert :ok = RateLimit.check(:new, 2, 60_000, max_entries: 2)
      assert [] = :ets.lookup(table, :short)
      assert {:error, :rate_limited} = RateLimit.check(:existing, 2, 60_000, max_entries: 2)
    end

    test "browser and pre-auth admission leave capacity for API client counters" do
      for pool <- [:auth, :api_pre_auth, :api_client] do
        assert :ok = RateLimit.check(:first, 1, 60_000, pool: pool, max_entries: 1)

        assert {:error, :rate_limited} =
                 RateLimit.check(:second, 1, 60_000, pool: pool, max_entries: 1)
      end
    end

    test "unavailable admission fails closed" do
      assert :unavailable = RateLimit.Counters.admit(:absent_test_counter_pool, :key, 0, 1)
    end

    test "concurrent boundary requests admit at most the configured max" do
      key = {:concurrent, System.unique_integer([:positive])}
      max = 5

      results =
        1..40
        |> Task.async_stream(fn _ -> RateLimit.check(key, max, 60_000) end,
          max_concurrency: 40,
          timeout: 5_000
        )
        |> Enum.map(fn {:ok, result} -> result end)

      assert Enum.count(results, &(&1 == :ok)) == max
      assert Enum.count(results, &(&1 == {:error, :rate_limited})) == 40 - max
    end
  end

  defp build_conn(path, ip \\ "127.0.0.1") do
    %{Plug.Test.conn(:get, path) | remote_ip: parse_test_ip(ip)}
  end

  defp parse_test_ip(ip) when is_tuple(ip), do: ip

  defp parse_test_ip(ip) do
    {a, b, c, d} =
      ip
      |> String.split(".")
      |> Enum.map(&String.to_integer/1)
      |> List.to_tuple()

    {a, b, c, d}
  end
end
