# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.HTTP do
  @moduledoc """
  Host-owned HTTP for native import connectors.

  The host binds a persisted connection, descriptor and monotonic deadline into
  the callback exposed as `Context.http`. Connectors receive neither a
  secret lookup API nor transport options. API-token authentication uses the
  active `api_token` secret on that connection and injects it as a Bearer header, or alone when the
  descriptor declares `auth_header: :raw`.

  Requests use exact declared HTTPS origins, public-address DNS pinning, bounded
  bodies, shared request budgets and no redirects or automatic retries. A trusted
  host may supply `transport: fn req_options -> Req.request(req_options) end` for
  fixture replay; connector request maps cannot choose their transport.

  JSON integer numbers stay integers; fractional numbers become exact decimal
  strings before reaching connectors. Monetary source values never pass through
  a binary floating-point conversion.
  """

  alias Backfill.Connectors.{Descriptor, Error}
  alias Backfill.Domains.Platform
  alias Backfill.Platform.{ConnectorRateLimitBudget, HttpAllowlist, TenantHttpBudget}
  alias Backfill.Resources.{Tenant, TenantConnection}
  alias Backfill.Secrets

  @request_keys [:url, :method, :params, :json, :headers]
  @forbidden_headers ~w(authorization proxy-authorization cookie host x-forwarded-for x-real-ip x-execution-id)

  @spec bind(TenantConnection.t(), Descriptor.t(), integer(), keyword()) :: function()
  def bind(%TenantConnection{} = connection, %Descriptor{} = descriptor, deadline_ms, opts \\ [])
      when is_integer(deadline_ms) do
    transport = Keyword.get(opts, :transport, &Req.request/1)

    fn request -> request(connection, descriptor, deadline_ms, transport, request) end
  end

  defp request(connection, descriptor, deadline, transport, request) do
    with :ok <- validate_request(request, descriptor),
         {:ok, connection} <- current_connection(connection, descriptor),
         {:ok, token} <- auth_token(connection, descriptor),
         {:ok, target} <- prepare_target(request.url, descriptor),
         :ok <- consume_budget(connection, descriptor),
         {:ok, options} <-
           request_options(request, target, authorization(token, descriptor), deadline),
         {:ok, response} <- perform_request(transport, options) do
      response(response, token)
    end
  rescue
    _error -> error(:transient, "Connector HTTP request could not be prepared.")
  end

  defp validate_request(%{url: url} = request, descriptor) when is_binary(url) do
    uri = URI.parse(url)
    method = Map.get(request, :method, :get)
    headers = Map.get(request, :headers, [])

    valid? =
      Enum.all?(Map.keys(request), &(&1 in @request_keys)) and method in [:get, :post] and
        declared_destination?(uri, descriptor.http_origins) and
        valid_params?(Map.get(request, :params, %{})) and is_list(headers) and
        Enum.all?(headers, fn
          {name, value} when is_binary(name) and is_binary(value) ->
            String.downcase(name) not in @forbidden_headers and
              not String.contains?(name <> value, ["\r", "\n"])

          _header ->
            false
        end)

    if valid?, do: :ok, else: error(:invalid_config, "Unsupported connector HTTP request.")
  rescue
    _error -> error(:invalid_config, "Unsupported connector HTTP request.")
  end

  defp validate_request(_request, _descriptor),
    do: error(:invalid_config, "Unsupported connector HTTP request.")

  defp valid_params?(params) when is_map(params) do
    Enum.all?(params, fn {key, value} ->
      (is_binary(key) or is_atom(key)) and
        Enum.all?(List.wrap(value), fn item ->
          is_binary(item) or is_number(item) or is_boolean(item)
        end)
    end)
  end

  defp valid_params?(_params), do: false

  defp declared_destination?(uri, origins) do
    origin = URI.to_string(%URI{scheme: uri.scheme, host: uri.host, port: uri.port})

    uri.scheme == "https" and is_binary(uri.host) and is_nil(uri.userinfo) and
      is_nil(uri.fragment) and origin in origins
  end

  defp current_connection(connection, descriptor) do
    fields = [:id, :tenant_id, :connector, :connection_id, :secret_ref, :config, :sync_settings]
    expected = Map.take(connection, fields)

    with {:ok, %TenantConnection{enabled: true} = current} <-
           Platform.get_connection(connection.id, tenant: connection.tenant_id, authorize?: false),
         true <- current.connector == descriptor.key,
         ^expected <- Map.take(current, fields) do
      {:ok, current}
    else
      _missing_or_changed -> error(:auth, "Connector connection is unavailable or has changed.")
    end
  end

  defp auth_token(_connection, %{auth: :none}), do: {:ok, nil}

  defp auth_token(connection, %{auth: :api_token, secret_names: names}) do
    secret =
      if "api_token" in names do
        Secrets.get_by_ref(%Tenant{id: connection.tenant_id}, connection.secret_ref, "api_token")
      end

    case secret do
      %{connector: connector, encrypted_value: token}
      when connector == connection.connector and is_binary(token) and byte_size(token) > 0 ->
        {:ok, token}

      _missing ->
        error(:auth, "The connection requires an active API token.")
    end
  end

  defp auth_token(_connection, _descriptor),
    do: error(:unsupported, "Unsupported connector authentication mode.")

  defp prepare_target(url, descriptor) do
    {:ok, HttpAllowlist.prepare_request!(url, %{"http" => descriptor.http_origins})}
  rescue
    _error -> error(:invalid_config, "Connector HTTP destination is unavailable or disallowed.")
  end

  defp consume_budget(connection, descriptor) do
    TenantHttpBudget.check!(connection.tenant_id)
    policy = ConnectorRateLimitBudget.default_policy()

    budgets = [
      ConnectorRateLimitBudget.budget(
        :provider,
        descriptor.provider,
        descriptor.provider,
        policy["provider"]
      ),
      ConnectorRateLimitBudget.budget(
        :connection,
        connection.id,
        descriptor.provider,
        policy["connection"]
      )
    ]

    case ConnectorRateLimitBudget.consume(budgets) do
      {:ok, _consumed} -> :ok
      {:error, %{retry_after_ms: retry_after_ms}} -> throttled(retry_after_ms)
      {:error, _reason} -> error(:transient, "Connector HTTP budget is unavailable.")
    end
  rescue
    _error -> throttled(1_000)
  end

  defp authorization(nil, _descriptor), do: nil
  defp authorization(token, %{auth_header: :raw}), do: token
  defp authorization(token, _descriptor), do: "Bearer " <> token

  defp request_options(request, target, authorization, deadline) do
    remaining = min(deadline - System.monotonic_time(:millisecond), 30_000)
    body = if Map.has_key?(request, :json), do: Jason.encode!(request.json)

    cond do
      remaining <= 0 ->
        error(:timeout, "Connector HTTP deadline exceeded.")

      is_binary(body) and byte_size(body) > HttpAllowlist.max_request_bytes() ->
        error(:invalid_payload, "Connector HTTP request body is too large.")

      true ->
        headers = Map.get(request, :headers, [])

        headers =
          if authorization, do: [{"authorization", authorization} | headers], else: headers

        headers = if body, do: [{"content-type", "application/json"} | headers], else: headers

        options = [
          url: target.url,
          method: Map.get(request, :method, :get),
          params: query_params(Map.get(request, :params, %{})),
          headers: headers,
          receive_timeout: remaining,
          pool_timeout: remaining,
          connect_options: [timeout: remaining],
          retry: false,
          redirect: false,
          decode_body: false,
          into: bounded_body()
        ]

        options = if body, do: Keyword.put(options, :body, body), else: options
        {:ok, HttpAllowlist.put_security_connect_options(options, target.connect_options)}
    end
  rescue
    _error -> error(:invalid_payload, "Connector HTTP request body is not valid JSON.")
  end

  defp query_params(params) do
    params = Map.reject(params, fn {_key, value} -> is_nil(value) end)

    if Enum.any?(params, fn {_key, value} -> is_list(value) end) do
      Enum.flat_map(params, fn {key, value} -> Enum.map(List.wrap(value), &{key, &1}) end)
    else
      params
    end
  end

  defp perform_request(transport, options) do
    case transport.(options) do
      {:ok, %{status: status, headers: headers, body: _body} = response}
      when is_integer(status) and is_map(headers) ->
        {:ok, response}

      {:error, %Req.TransportError{reason: :timeout}} ->
        error(:timeout, "Connector HTTP request timed out.")

      _error ->
        error(:transient, "Connector HTTP request failed.")
    end
  rescue
    _error -> error(:transient, "Connector HTTP request failed.")
  catch
    _kind, _reason -> error(:transient, "Connector HTTP request failed.")
  end

  defp response(%{status: status}, _token) when status in [401, 403],
    do: error(:auth, "The provider rejected connector authentication.")

  defp response(%{status: 429, headers: headers}, _token) do
    retry_after = headers |> Map.get("retry-after", []) |> List.wrap() |> List.first()

    case Integer.parse(retry_after || "") do
      {seconds, ""} when seconds >= 0 -> throttled(min(seconds, 3_600) * 1_000)
      _unknown -> throttled(1_000)
    end
  end

  defp response(%{status: status}, _token) when status >= 500,
    do: error(:transient, "The provider is temporarily unavailable.")

  defp response(%{status: status}, _token) when status not in 200..299,
    do: error(:invalid_payload, "The provider rejected the request or returned a redirect.")

  defp response(%{body: body} = response, token) do
    body = if is_binary(body), do: body, else: Jason.encode!(body)

    if byte_size(body) > HttpAllowlist.max_response_bytes() do
      error(:invalid_payload, "Connector HTTP response body is too large.")
    else
      # Provider errors and echoed credentials never become diagnostic data.
      body =
        case Jason.decode(body, floats: :decimals) do
          {:ok, decoded} -> decoded
          {:error, _reason} -> body
        end

      {:ok,
       %{
         status: response.status,
         headers: redact(response.headers, token),
         body: redact(body, token)
       }}
    end
  rescue
    _error -> error(:invalid_payload, "Connector HTTP response is invalid.")
  end

  # Preserve compact provider exponents rather than expanding an otherwise small
  # response into an unbounded string before connector validation can run.
  defp redact(%Decimal{exp: exponent} = value, _token) do
    format = if exponent in -100..100, do: :normal, else: :scientific
    Decimal.to_string(value, format)
  end

  defp redact(value, token) when is_binary(value) and is_binary(token),
    do: String.replace(value, token, "[REDACTED]")

  defp redact(value, token) when is_list(value), do: Enum.map(value, &redact(&1, token))

  defp redact(value, token) when is_map(value),
    do: Map.new(value, fn {key, item} -> {redact(key, token), redact(item, token)} end)

  defp redact(value, _token), do: value

  defp bounded_body do
    fn {:data, data}, {request, response} ->
      body = (response.body || "") <> data
      response = %{response | body: body}

      if byte_size(body) > HttpAllowlist.max_response_bytes(),
        do: {:halt, {request, response}},
        else: {:cont, {request, response}}
    end
  end

  defp throttled(retry_after_ms),
    do:
      {:error,
       %Error{
         kind: :throttled,
         message: "Connector HTTP rate limit reached.",
         retry_after_ms: retry_after_ms
       }}

  defp error(kind, message), do: {:error, %Error{kind: kind, message: message}}
end
