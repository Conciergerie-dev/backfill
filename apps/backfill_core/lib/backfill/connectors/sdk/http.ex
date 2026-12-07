# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.SDK.HTTP do
  @moduledoc """
  HTTP client helpers for testing connector credentials.

  Built on Req for automatic JSON parsing, retries, and middleware.
  Provides chainable API for clean connection testing code.

  ## Chainable API

  The chainable API threads `{:ok, connection}` tuples through operations,
  short-circuiting on errors:

      def test_connection(connection) do
        connection
        |> require_field(:api_key, "API key missing")
        |> get("https://api.example.com/test",
            auth: {:bearer, connection.api_key},
            timeout: 5_000
          )
        |> extract_success(fn %{body: body} -> body["message"] || "Success" end)
        |> or_error(:unauthorized, "Invalid API key")
        |> or_error(:network, "Network error")
      end

  ## Direct Req Usage

  For more complex cases, use Req directly with `handle_http_response/2`:

      def test_connection(connection) do
        Req.get("https://api.example.com/test",
          auth: {:bearer, connection.api_key},
          headers: [{"x-api-version", "2024-01"}]
        )
        |> handle_http_response(
            success: fn %{body: body} -> "Connected to \#{body["name"]}" end,
            unauthorized: "Bad credentials",
            network: "Cannot reach server"
          )
      end

  ## Custom Headers and Auth

  Both approaches support custom headers and various auth strategies:

      # Bearer token
      get(conn, url, auth: {:bearer, conn.token})

      # Basic auth
      get(conn, url, auth: {:basic, {conn.username, conn.password}})

      # Custom headers
      get(conn, url,
        headers: [{"x-api-key", conn.api_key}, {"x-version", "v2"}],
        timeout: 10_000
      )

  ## JSON Auto-Parsing

  Req automatically parses JSON responses when Content-Type is application/json:

      %{body: %{"name" => "Acme Corp"}}  # Already parsed!

  No manual JSON.decode needed.
  """

  @type connection :: map()
  @type field_error_map :: %{optional(atom()) => String.t()}
  @type ok_tuple :: {:ok, connection() | String.t() | Req.Response.t()}
  @type error_tuple ::
          {:error, field_error_map()}
          | {:error, atom(), String.t()}
          | {:error, String.t()}
  @type result :: ok_tuple() | error_tuple()
  @type req_response :: {:ok, Req.Response.t()} | {:error, Exception.t()}

  alias Backfill.Platform.HttpAllowlist

  @doc """
  Returns Req options with default retry/backoff enabled.

  Use this for connector requests that should retry transient failures.

  Defaults:
  - `retry: :safe_transient`
  - `max_retries: 2`

  Pass the returned keyword list into `get/3` or `post/4` via the `:req` option.
  """
  @spec with_retry(keyword(), keyword()) :: keyword()
  def with_retry(req_opts \\ [], overrides \\ []) do
    defaults = [retry: :safe_transient, max_retries: 2]

    defaults
    |> Keyword.merge(req_opts)
    |> Keyword.merge(overrides)
  end

  @doc """
  Validates a required field is present in connection.

  Returns `{:ok, connection}` if present, `{:error, message}` otherwise.

  ## Examples

      require_field(%{api_key: "sk_123"}, :api_key, "API key required")
      # => {:ok, %{api_key: "sk_123"}}

      require_field(%{}, :api_key, "API key required")
      # => {:error, "API key required"}
  """
  @spec require_field(connection(), atom(), String.t()) :: ok_tuple() | error_tuple()
  def require_field({:ok, connection}, field, error_message),
    do: require_field(connection, field, error_message)

  def require_field({:error, _} = error, _field, _error_message), do: error

  def require_field(connection, field, error_message) when is_map(connection) do
    value = Map.get(connection, field)

    if is_nil(value) || value == "" do
      {:error, %{field => error_message}}
    else
      {:ok, connection}
    end
  end

  @doc """
  Performs HTTP GET request using Req.

  Accepts either a connection map or `{:ok, connection}` tuple for chaining.

  ## Options

  - `:auth` - `{:bearer, token}` or `{:basic, {user, pass}}`
  - `:headers` - List of header tuples
  - `:params` - Query parameters map
  - `:timeout` - Timeout in milliseconds (default: 30_000)
  - `:req` - Additional Req options (merged in)

  ## Examples

      # Chainable
      connection
      |> require_field(:api_key, "Missing key")
      |> get("https://api.example.com/test",
          auth: {:bearer, connection.api_key}
        )

      # Direct
      get(connection, "https://api.example.com/test",
        headers: [{"x-custom", "value"}],
        timeout: 10_000
      )
  """
  @spec get(connection() | ok_tuple() | error_tuple(), String.t(), keyword()) ::
          req_response() | error_tuple()
  def get({:ok, connection}, url, opts), do: get(connection, url, opts)
  def get({:error, _} = error, _url, _opts), do: error

  def get(connection, url, opts) when is_map(connection) do
    {request_fun, opts} = pop_request_fun(opts, &Req.get/2)
    request = HttpAllowlist.prepare_request!(url, http_permissions(url, opts))
    req_opts = build_req_opts(opts, request)

    # Req automatically parses JSON responses
    request_fun.(request.url, req_opts)
  end

  @doc """
  Performs HTTP POST request using Req.

  ## Options

  Same as `get/3`, plus:
  - `:json` - Body as map (automatically JSON-encoded)
  - `:form` - Body as form data

  ## Examples

      post(connection, "https://api.example.com/validate",
        %{api_key: connection.api_key},
        json: true
      )

      # Or let Req auto-detect
      post(connection, url, %{key: "value"},
        auth: {:bearer, token}
      )
  """
  @spec post(connection() | ok_tuple() | error_tuple(), String.t(), map(), keyword()) ::
          req_response() | error_tuple()
  def post({:ok, connection}, url, body, opts), do: post(connection, url, body, opts)
  def post({:error, _} = error, _url, _body, _opts), do: error

  def post(connection, url, body, opts) when is_map(connection) do
    {request_fun, opts} = pop_request_fun(opts, &Req.post/2)
    request = HttpAllowlist.prepare_request!(url, http_permissions(url, opts))

    req_opts =
      opts
      |> build_req_opts(request)
      |> Keyword.put(:json, body)

    request_fun.(request.url, req_opts)
  end

  @doc """
  Extracts success value from Req response.

  Calls handler function with successful response (2xx status),
  or passes through errors unchanged for `or_error/3` to handle.

  ## Examples

      response
      |> extract_success(fn %{body: body} ->
          "Connected to \#{body["name"]}"
         end)

      # With simple string
      response
      |> extract_success(fn _ -> "Connection successful" end)
  """
  @spec extract_success(req_response() | error_tuple(), (Req.Response.t() -> String.t())) ::
          ok_tuple() | error_tuple() | req_response()
  def extract_success({:ok, %{status: status} = response}, handler)
      when status >= 200 and status < 300 do
    {:ok, handler.(response)}
  end

  def extract_success({:ok, _response} = resp, _handler) do
    # Non-2xx response, return as-is for or_error to handle
    resp
  end

  def extract_success({:error, _} = error, _handler), do: error

  @doc """
  Maps specific HTTP status or error to custom message.

  Converts Req responses to `{:ok, message}` or `{:error, message}`.

  ## Status Atoms

  - `:unauthorized` - HTTP 401
  - `:forbidden` - HTTP 403
  - `:not_found` - HTTP 404
  - `:server_error` - HTTP 5xx
  - `:network` - Network/transport errors

  ## Examples

      response
      |> or_error(:unauthorized, "Invalid API key")
      |> or_error(:not_found, "Endpoint not found")
      |> or_error(:network, "Unable to reach server")

      # First matching error wins
      response
      |> or_error(:unauthorized, "Bad creds")
      |> or_error(:server_error, "Server down")
  """
  @spec or_error(ok_tuple() | req_response() | error_tuple(), atom(), String.t()) ::
          ok_tuple() | error_tuple()
  # Already successful string, pass through
  def or_error({:ok, message}, _status, _error_msg) when is_binary(message) do
    {:ok, message}
  end

  def or_error({:error, errors} = error, _status, _error_msg)
      when is_map(errors) and not is_struct(errors),
      do: error

  def or_error({:error, _reason, _message} = error, _status, _error_msg), do: error

  # HTTP status matching
  def or_error({:ok, %{status: 401}}, :unauthorized, error_msg),
    do: {:error, :unauthorized, error_msg}

  def or_error({:ok, %{status: 403}}, :forbidden, error_msg),
    do: {:error, :forbidden, error_msg}

  def or_error({:ok, %{status: 404}}, :not_found, error_msg),
    do: {:error, :not_found, error_msg}

  def or_error({:ok, %{status: status}}, :server_error, error_msg) when status >= 500 do
    {:error, :server_error, error_msg}
  end

  # Network/transport errors
  def or_error({:error, %Req.TransportError{}}, :network, error_msg),
    do: {:error, :network, error_msg}

  def or_error({:error, %Mint.TransportError{}}, :network, error_msg),
    do: {:error, :network, error_msg}

  # Decompression errors - extract the actual error from the data
  def or_error({:error, %Req.DecompressError{data: data}}, status, error_msg)
      when is_binary(data) do
    case Jason.decode(data) do
      {:ok, %{"status" => http_status} = body} ->
        # Re-route through or_error with the decoded response
        or_error({:ok, %{status: http_status, body: body}}, status, error_msg)

      _ ->
        {:error, :decompression, error_msg}
    end
  end

  def or_error({:error, %Req.DecompressError{}}, :network, error_msg),
    do: {:error, :decompression, error_msg}

  # Pass through unmatched
  def or_error({:ok, response}, _status, _error_msg), do: {:ok, response}
  def or_error({:error, _} = error, _status, _error_msg), do: error

  @doc """
  Direct response handler for Req responses.

  More flexible than chainable API, useful for complex cases.

  ## Handler Keys

  - `:success` - Function or string for 2xx responses
  - `:unauthorized` - 401 error message
  - `:forbidden` - 403 error message
  - `:not_found` - 404 error message
  - `:server_error` - 5xx error message
  - `:network` - Network/transport error message
  - `:default` - Fallback message for other errors

  ## Examples

      Req.get(url)
      |> handle_http_response(
          success: fn %{body: body} -> "Got: \#{body["value"]}" end,
          unauthorized: "Bad credentials",
          network: "Cannot reach server",
          default: "Unknown error"
        )
  """
  @spec handle_http_response(req_response(), keyword()) :: ok_tuple() | error_tuple()
  def handle_http_response({:ok, %{status: status} = response}, handlers)
      when status >= 200 and status < 300 do
    case handlers[:success] do
      fun when is_function(fun, 1) -> {:ok, fun.(response)}
      message when is_binary(message) -> {:ok, message}
      nil -> {:ok, "Connection successful"}
    end
  end

  def handle_http_response({:ok, %{status: 401}}, handlers) do
    {:error, :unauthorized, handlers[:unauthorized] || handlers[:default] || "Unauthorized"}
  end

  def handle_http_response({:ok, %{status: 403}}, handlers) do
    {:error, :forbidden, handlers[:forbidden] || handlers[:default] || "Forbidden"}
  end

  def handle_http_response({:ok, %{status: 404}}, handlers) do
    {:error, :not_found, handlers[:not_found] || handlers[:default] || "Not found"}
  end

  def handle_http_response({:ok, %{status: status}}, handlers) when status >= 500 do
    {:error, :server_error, handlers[:server_error] || handlers[:default] || "Server error"}
  end

  def handle_http_response({:error, %Req.TransportError{}}, handlers) do
    {:error, :network, handlers[:network] || handlers[:default] || "Network error"}
  end

  def handle_http_response({:error, %Mint.TransportError{}}, handlers) do
    {:error, :network, handlers[:network] || handlers[:default] || "Network error"}
  end

  def handle_http_response({:error, _}, handlers) do
    {:error, :unknown, handlers[:default] || "Unknown error"}
  end

  # Private helper functions

  defp build_req_opts(opts, request) do
    req_opts =
      []
      |> maybe_add_auth(opts[:auth])
      |> maybe_add_headers(opts[:headers])
      |> maybe_add_params(opts[:params])
      |> Keyword.put(:receive_timeout, opts[:timeout] || 30_000)
      |> Keyword.put(:retry, :safe_transient)
      |> Keyword.put(:max_retries, 2)

    req_opts
    |> Kernel.++(HttpAllowlist.req_options())
    |> Keyword.merge(opts[:req] || [])
    |> HttpAllowlist.put_security_connect_options(request.connect_options)
  end

  defp pop_request_fun(opts, default_fun) do
    req_opts = opts[:req] || []
    {request_fun, req_opts} = Keyword.pop(req_opts, :request, default_fun)
    {request_fun, Keyword.put(opts, :req, req_opts)}
  end

  defp maybe_add_auth(req_opts, {:bearer, token}) do
    Keyword.put(req_opts, :auth, {:bearer, token})
  end

  defp maybe_add_auth(req_opts, {:basic, {user, pass}}) do
    Keyword.put(req_opts, :auth, {user, pass})
  end

  defp maybe_add_auth(req_opts, nil), do: req_opts

  defp maybe_add_headers(req_opts, [_ | _] = headers) do
    headers =
      headers
      |> Enum.into(%{}, fn {key, value} -> {to_string(key), value} end)
      |> HttpAllowlist.sanitize_headers()
      |> Map.to_list()

    Keyword.put(req_opts, :headers, headers)
  end

  defp maybe_add_headers(req_opts, _), do: req_opts

  defp maybe_add_params(req_opts, params) when is_map(params) and map_size(params) > 0 do
    Keyword.put(req_opts, :params, params)
  end

  defp maybe_add_params(req_opts, _), do: req_opts

  defp http_permissions(url, opts) do
    Keyword.get(opts, :permissions) || %{"http" => [url]}
  end
end
