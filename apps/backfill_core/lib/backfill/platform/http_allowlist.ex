# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.HttpAllowlist do
  @moduledoc """
  URL validation and SSRF protection for outbound HTTP requests from scripts.

  Validates URLs against permission patterns, enforces HTTPS-only,
  and blocks requests to private/internal IP addresses.
  """

  @max_request_bytes 10_485_760
  @max_response_bytes 5_242_880

  @blocked_headers MapSet.new(["host", "x-forwarded-for", "x-real-ip", "x-execution-id"])

  @blocked_cidr_strings [
    # IPv4 special-use ranges, private networks, and non-public routing space.
    "0.0.0.0/8",
    "10.0.0.0/8",
    "100.64.0.0/10",
    "127.0.0.0/8",
    "169.254.0.0/16",
    "172.16.0.0/12",
    "192.0.0.0/24",
    "192.0.2.0/24",
    "192.88.99.0/24",
    "192.168.0.0/16",
    "198.18.0.0/15",
    "198.51.100.0/24",
    "203.0.113.0/24",
    "224.0.0.0/4",
    "240.0.0.0/4",
    "255.255.255.255/32",
    # IPv6 loopback, local, translation, documentation, and multicast ranges.
    "::/128",
    "::1/128",
    "::ffff:0:0/96",
    "64:ff9b::/96",
    "64:ff9b:1::/48",
    "100::/64",
    "2001::/23",
    "2001:2::/48",
    "2001:db8::/32",
    "2002::/16",
    "fc00::/7",
    "fe80::/10",
    "ff00::/8"
  ]

  @blocked_cidrs Enum.map(@blocked_cidr_strings, &InetCidr.parse_cidr!/1)

  @doc "Maximum request body size in bytes (10MB)."
  def max_request_bytes, do: @max_request_bytes

  @doc "Maximum response body size in bytes (5MB)."
  def max_response_bytes, do: @max_response_bytes

  @doc """
  Validates a URL against the given permission patterns.

  Performs full pre-flight checks:
  1. Parses URL and enforces HTTPS scheme
  2. Resolves hostname and checks for SSRF (private IPs)
  3. Matches against permission URL patterns

  Raises on validation failure.
  """
  def validate!(url, permissions) do
    prepare_request!(url, permissions)
    :ok
  end

  @doc """
  Validates a URL and returns request settings that pin the connection target.

  The returned `:url` uses one of the preflight-resolved public IP addresses
  while `:connect_options` keeps the original hostname for TLS verification,
  SNI, and Host handling. This prevents a second DNS lookup during the actual
  socket connection from rebinding to an internal address.
  """
  def prepare_request!(url, permissions) do
    uri = parse_url!(url)
    check_https!(uri)
    pinned_request = check_ssrf_and_pin!(uri)
    check_permission!(uri, permissions)
    pinned_request
  end

  @doc """
  Strips blocked headers from a header map.

  Removes `host`, `x-forwarded-for`, `x-real-ip`, and `x-execution-id`.
  """
  def sanitize_headers(headers) when is_map(headers) do
    Map.reject(headers, fn {key, _} ->
      String.downcase(to_string(key)) in @blocked_headers
    end)
  end

  def sanitize_headers(_), do: %{}

  @doc "Returns Req options from config (used for test adapter injection)."
  def req_options do
    Application.get_env(:backfill_core, __MODULE__, [])
    |> Keyword.get(:req_options, [])
  end

  @doc """
  Merges SSRF preflight connection pinning into Req options and disables
  redirects so follow-up URLs cannot bypass the allowlist preflight.
  """
  def put_security_connect_options(opts, security_connect_options) do
    opts = Keyword.put(opts, :redirect, false)

    if security_connect_options == [] do
      opts
    else
      put_connect_options(opts, security_connect_options)
    end
  end

  defp put_connect_options(opts, security_connect_options) do
    existing_connect_options = Keyword.get(opts, :connect_options, [])

    Keyword.put(
      opts,
      :connect_options,
      merge_connect_options(existing_connect_options, security_connect_options)
    )
  end

  # --- Private ---

  defp parse_url!(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: nil} ->
        raise "Invalid URL: missing scheme — #{url}"

      %URI{host: nil} ->
        raise "Invalid URL: missing host — #{url}"

      %URI{host: ""} ->
        raise "Invalid URL: empty host — #{url}"

      uri ->
        uri
    end
  end

  defp parse_url!(url), do: raise("Invalid URL: expected string, got #{inspect(url)}")

  defp check_https!(%URI{scheme: "https"}), do: :ok

  defp check_https!(%URI{scheme: scheme}) do
    raise "HTTP requests must use HTTPS, got #{scheme}"
  end

  defp check_ssrf_and_pin!(%URI{host: host} = uri) do
    # When a test plug is configured, skip DNS resolution (Req.Test handles routing)
    if test_plug_configured?() do
      check_ssrf_host_only!(host)
      %{url: URI.to_string(uri), connect_options: []}
    else
      check_ssrf_with_dns_and_pin!(uri)
    end
  end

  defp check_ssrf_with_dns_and_pin!(%URI{host: host} = uri) do
    host_charlist = String.to_charlist(host)

    addrs = resolve_addresses(host_charlist)

    if addrs == [] do
      raise "Could not resolve hostname: #{host}"
    end

    Enum.each(addrs, fn addr ->
      if blocked_ip?(addr) do
        raise "Request blocked: #{host} resolves to a private/internal IP address"
      end
    end)

    address = hd(addrs)

    %{
      url: URI.to_string(%{uri | host: address_to_string(address)}),
      connect_options: connect_options_for(host, address)
    }
  end

  defp check_ssrf_host_only!(host) do
    lower = String.downcase(host)

    if lower == "localhost" or blocked_ip_literal?(host) do
      raise "Request blocked: #{host} resolves to a private/internal IP address"
    end
  end

  defp test_plug_configured? do
    case Keyword.get(req_options(), :plug) do
      nil -> false
      _ -> true
    end
  end

  defp resolve_addresses(host_charlist) do
    case resolver_fun() do
      fun when is_function(fun, 1) ->
        fun.(List.to_string(host_charlist))

      _ ->
        system_resolve_addresses(host_charlist)
    end
  end

  defp system_resolve_addresses(host_charlist) do
    ipv4 =
      case :inet.getaddr(host_charlist, :inet) do
        {:ok, addr} -> [addr]
        _ -> []
      end

    ipv6 =
      case :inet.getaddr(host_charlist, :inet6) do
        {:ok, addr} -> [addr]
        _ -> []
      end

    ipv4 ++ ipv6
  end

  defp resolver_fun do
    Application.get_env(:backfill_core, __MODULE__, [])
    |> Keyword.get(:resolver_fun)
  end

  defp address_to_string(address), do: address |> :inet.ntoa() |> to_string()

  defp connect_options_for(host, address) do
    base = [hostname: host]

    if ipv6_address?(address) do
      Keyword.put(base, :transport_opts, inet6: true)
    else
      base
    end
  end

  defp ipv6_address?(address), do: tuple_size(address) == 8

  defp blocked_ip_literal?(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, address} -> blocked_ip?(address)
      {:error, :einval} -> false
    end
  end

  defp blocked_ip?(address) do
    Enum.any?(@blocked_cidrs, &InetCidr.contains?(&1, address))
  end

  defp merge_connect_options(existing_connect_options, security_connect_options) do
    Keyword.merge(existing_connect_options, security_connect_options, fn
      :transport_opts, existing_transport_opts, security_transport_opts ->
        Keyword.merge(existing_transport_opts, security_transport_opts)

      _key, _existing, security ->
        security
    end)
  end

  defp check_permission!(%URI{} = uri, permissions) do
    patterns = get_in(permissions, ["http"]) || []
    url_string = URI.to_string(uri)

    unless Enum.any?(patterns, &pattern_matches?(&1, url_string, uri)) do
      raise "URL not allowed by permissions: #{url_string}"
    end
  end

  defp pattern_matches?(pattern, _url_string, uri) when is_binary(pattern) do
    case URI.parse(pattern) do
      %URI{scheme: pattern_scheme, host: pattern_host, port: pattern_port, path: pattern_path} ->
        scheme_matches?(pattern_scheme, uri.scheme) &&
          wildcard_host_path_allowed?(pattern_host, pattern_path) &&
          host_matches?(pattern_host, uri.host) &&
          port_matches?(pattern_port, uri.port) &&
          path_matches?(pattern_path, uri.path)

      _ ->
        false
    end
  end

  defp scheme_matches?(nil, _), do: false
  defp scheme_matches?(ps, us), do: String.downcase(ps) == String.downcase(us)

  defp host_matches?(nil, _), do: false
  defp host_matches?("*", uri_host), do: is_binary(uri_host) and uri_host != ""

  defp host_matches?("*." <> pattern_suffix, uri_host)
       when pattern_suffix != "" and is_binary(uri_host) do
    suffix = "." <> String.downcase(pattern_suffix)
    host = String.downcase(uri_host)

    String.ends_with?(host, suffix) and host != String.trim_leading(suffix, ".")
  end

  defp host_matches?(pattern_host, uri_host)
       when is_binary(pattern_host) and is_binary(uri_host) do
    String.downcase(pattern_host) == String.downcase(uri_host)
  end

  defp host_matches?(_pattern_host, _uri_host), do: false

  defp wildcard_host_path_allowed?("*", path) when is_binary(path) do
    case String.split(path, "/", trim: true) do
      [first | _rest] -> !String.contains?(first, "*")
      [] -> false
    end
  end

  defp wildcard_host_path_allowed?("*", _path), do: false
  defp wildcard_host_path_allowed?(_host, _path), do: true

  defp port_matches?(nil, _uri_port), do: false
  defp port_matches?(pattern_port, uri_port), do: pattern_port == uri_port

  defp path_matches?(nil, _), do: true
  defp path_matches?("/", _), do: true

  defp path_matches?(pattern_path, uri_path) do
    pattern_path = normalize_path(pattern_path)
    uri_path = normalize_path(uri_path)

    if String.ends_with?(pattern_path, "*") do
      pattern_path
      |> String.trim_trailing("*")
      |> String.trim_trailing("/")
      |> wildcard_path_matches?(uri_path)
    else
      pattern_path == uri_path
    end
  end

  defp wildcard_path_matches?("", _uri_path), do: true
  defp wildcard_path_matches?("/", _uri_path), do: true

  defp wildcard_path_matches?(prefix, uri_path) do
    uri_path == prefix or String.starts_with?(uri_path, prefix <> "/")
  end

  defp normalize_path(nil), do: "/"

  defp normalize_path(path) do
    path
    |> URI.decode()
    |> Path.expand("/")
  end
end
