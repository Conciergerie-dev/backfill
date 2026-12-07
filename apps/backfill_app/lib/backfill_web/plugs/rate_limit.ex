# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.RateLimit do
  @moduledoc """
  ETS-based rate limiting plug using a fixed-window counter.

  ## Usage

      plug BackfillWeb.Plugs.RateLimit, max: 10, window_ms: 60_000

  Options:
  - `:max` - maximum requests per window (default: 5)
  - `:window_ms` - window duration in milliseconds (default: 60_000)
  - `:key_by` - `:ip`, `:api_client`, or `:api_client_or_ip` (default: `:ip`)
  - `:bucket` - fixed counter namespace (default: :default)
  - `:pool` - independent capacity for :auth, :api_pre_auth, or :api_client
  - `:max_entries` - reject new counters once the table reaches this size (default: 50_000)
  - `:trusted_proxy_cidrs` - proxy CIDRs whose X-Forwarded-For chains are trusted
  """
  import Plug.Conn

  alias BackfillWeb.Api.ResponseHelpers
  alias BackfillWeb.Plugs.RateLimit.Counters

  @behaviour Plug
  @trusted_proxy_cidrs_cache_key {__MODULE__, :trusted_proxy_cidrs}
  @default_trusted_proxy_cidrs [
    "127.0.0.0/8",
    "::1/128",
    "10.0.0.0/8",
    "172.16.0.0/12",
    "192.168.0.0/16"
  ]

  @impl Plug
  def init(opts) do
    trusted_proxy_cidrs =
      case Keyword.fetch(opts, :trusted_proxy_cidrs) do
        {:ok, cidrs} -> parse_trusted_proxy_cidrs(cidrs)
        :error -> :runtime
      end

    %{
      max: Keyword.get(opts, :max, 5),
      window_ms: Keyword.get(opts, :window_ms, 60_000),
      key_by: Keyword.get(opts, :key_by, :ip),
      bucket: Keyword.get(opts, :bucket, :default),
      pool: Keyword.get(opts, :pool, :auth),
      max_entries: Keyword.get(opts, :max_entries, 50_000),
      trusted_proxy_cidrs: trusted_proxy_cidrs
    }
  end

  @impl Plug
  def call(conn, %{max: max, window_ms: window_ms} = opts) do
    trusted_proxy_cidrs = trusted_proxy_cidrs(opts.trusted_proxy_cidrs)
    key = {opts.bucket, client_key(conn, opts.key_by, trusted_proxy_cidrs)}

    case check(key, max, window_ms, max_entries: opts.max_entries, pool: opts.pool) do
      {:error, :rate_limited} ->
        retry_after = div(window_ms + 999, 1000)

        response =
          ResponseHelpers.with_request_id(conn, %{
            status: "error",
            code: "rate_limited",
            message: "Too many requests. Please try again later."
          })

        conn
        |> put_resp_content_type("application/json")
        |> put_resp_header("retry-after", to_string(retry_after))
        |> send_resp(429, Jason.encode!(response))
        |> halt()

      :ok ->
        conn
    end
  end

  def check(key, max, window_ms, opts \\ []) do
    window = Integer.floor_div(System.monotonic_time(:millisecond), window_ms)
    counter_key = {key, window_ms, window}

    table = Counters.table(Keyword.get(opts, :pool, :auth))

    count =
      try do
        :ets.update_counter(table, counter_key, {2, 1})
      rescue
        ArgumentError ->
          Counters.admit(
            table,
            counter_key,
            (window + 1) * window_ms,
            Keyword.get(opts, :max_entries, 50_000)
          )
      end

    if is_integer(count) and count <= max, do: :ok, else: {:error, :rate_limited}
  end

  defp client_key(conn, :api_client, trusted_proxy_cidrs) do
    case conn.assigns[:api_client] do
      %{id: id} when not is_nil(id) -> {:api_client, id}
      _ -> {:ip, client_ip(conn, trusted_proxy_cidrs)}
    end
  end

  defp client_key(conn, :api_client_or_ip, trusted_proxy_cidrs) do
    client_key(conn, :api_client, trusted_proxy_cidrs)
  end

  defp client_key(conn, _key_by, trusted_proxy_cidrs) do
    {:ip, client_ip(conn, trusted_proxy_cidrs)}
  end

  defp client_ip(conn, trusted_proxy_cidrs) do
    remote_ip = normalize_ip(conn.remote_ip)

    chain =
      conn
      |> forwarded_for_ips()
      |> Kernel.++([remote_ip])
      |> Enum.reject(&is_nil/1)

    if trusted_proxy?(remote_ip, trusted_proxy_cidrs) do
      chain
      |> Enum.reverse()
      |> Enum.drop_while(&trusted_proxy?(&1, trusted_proxy_cidrs))
      |> List.first()
      |> Kernel.||(remote_ip)
      |> ip_to_string()
    else
      ip_to_string(remote_ip)
    end
  end

  defp forwarded_for_ips(conn) do
    conn
    |> get_req_header("x-forwarded-for")
    |> List.first()
    |> parse_forwarded_for_header()
  end

  defp parse_forwarded_for_header(value) when is_binary(value) do
    parsed =
      value
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.map(&parse_ip/1)

    if Enum.all?(parsed, &match?({:ok, _ip}, &1)) do
      Enum.map(parsed, fn {:ok, ip} -> normalize_ip(ip) end)
    else
      []
    end
  end

  defp parse_forwarded_for_header(_value), do: []

  defp trusted_proxy?(ip, cidrs) do
    ip = normalize_ip(ip)
    Enum.any?(cidrs, &InetCidr.contains?(&1, ip))
  end

  defp parse_trusted_proxy_cidrs(cidrs) when is_binary(cidrs) do
    case cidrs |> String.split(",", trim: true) |> Enum.map(&String.trim/1) do
      [] -> parse_trusted_proxy_cidrs(@default_trusted_proxy_cidrs)
      cidrs -> parse_trusted_proxy_cidrs(cidrs)
    end
  end

  defp parse_trusted_proxy_cidrs(cidrs) when is_list(cidrs) do
    parsed =
      cidrs
      |> Enum.map(&parse_cidr/1)
      |> Enum.reject(&is_nil/1)

    cond do
      parsed != [] -> parsed
      cidrs == [] -> []
      true -> default_trusted_proxy_cidrs()
    end
  end

  defp parse_trusted_proxy_cidrs(_), do: []

  defp parse_cidr(value) when is_binary(value) do
    case InetCidr.parse_cidr(value) do
      {:ok, cidr} -> cidr
      {:error, _} -> nil
    end
  end

  defp parse_cidr(_), do: nil

  defp trusted_proxy_cidrs(:runtime) do
    configured = configured_trusted_proxy_cidrs()

    case :persistent_term.get(@trusted_proxy_cidrs_cache_key, :missing) do
      {^configured, cidrs} ->
        cidrs

      _ ->
        cidrs = parse_trusted_proxy_cidrs(configured)
        :persistent_term.put(@trusted_proxy_cidrs_cache_key, {configured, cidrs})
        cidrs
    end
  end

  defp trusted_proxy_cidrs(cidrs), do: cidrs

  defp default_trusted_proxy_cidrs do
    @default_trusted_proxy_cidrs
    |> Enum.map(&parse_cidr/1)
    |> Enum.reject(&is_nil/1)
  end

  defp normalize_ip({0, 0, 0, 0, 0, 0xFFFF, high, low}) do
    {div(high, 256), rem(high, 256), div(low, 256), rem(low, 256)}
  end

  defp normalize_ip(ip), do: ip

  defp parse_ip(value) when is_binary(value) do
    case value |> String.to_charlist() |> :inet.parse_address() do
      {:ok, ip} -> {:ok, normalize_ip(ip)}
      {:error, _reason} = error -> error
    end
  end

  defp parse_ip(_), do: :error

  defp ip_to_string(ip), do: ip |> :inet.ntoa() |> to_string()

  defp configured_trusted_proxy_cidrs do
    Application.get_env(:backfill_app, :trusted_proxy_cidrs) ||
      Application.get_env(:backfill_web, :trusted_proxy_cidrs) ||
      System.get_env("TRUSTED_PROXY_CIDRS") ||
      @default_trusted_proxy_cidrs
  end
end
