# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.AnthropicClient do
  @moduledoc """
  HTTP client for the Anthropic Claude API.

  Provides synchronous access to Claude's Messages API with support for:
  - Tool use (function calling)
  - Error handling and retries
  - Rate limit awareness

  ## Configuration

  Set the API key in your config:

      config :backfill, Backfill.AnthropicClient,
        api_key: System.get_env("ANTHROPIC_API_KEY"),
        model: "claude-sonnet-4-6",
        max_tokens: 4096

  ## Usage

      # Simple message
      {:ok, response} = Backfill.AnthropicClient.message("What is 2+2?")

      # With system prompt and tools
      {:ok, response} = Backfill.AnthropicClient.message(
        "Create a journal entry for owner draw of $5000",
        system: "You are an accounting assistant...",
        tools: [some_tool()]
      )
  """

  require Logger

  @api_url "https://api.anthropic.com/v1/messages"
  @api_version "2023-06-01"
  @default_model "claude-haiku-4-5-20251001"
  @default_max_tokens 4096
  @max_retries 3
  @retry_delay_ms 1000

  @type message :: String.t() | [%{role: String.t(), content: String.t()}]
  @type tool :: %{name: String.t(), description: String.t(), input_schema: map()}
  @type tool_result :: %{tool_use_id: String.t(), content: String.t()}

  @type message_opts :: [
          system: String.t(),
          tools: [tool()],
          tool_results: [tool_result()],
          model: String.t(),
          max_tokens: pos_integer(),
          temperature: float(),
          stop_sequences: [String.t()]
        ]

  @doc """
  Send a message to Claude and get a response.

  Returns `{:ok, response}` with the full response map, or `{:error, reason}`.

  ## Options

  - `:system` - System prompt to set context
  - `:tools` - List of tool definitions for function calling
  - `:tool_results` - Results from previous tool calls (for multi-turn)
  - `:model` - Model to use (default: claude-haiku-4-5-20251001)
  - `:max_tokens` - Maximum tokens in response (default: 4096)
  - `:temperature` - Sampling temperature (0.0-1.0)
  - `:stop_sequences` - Sequences that stop generation
  """
  @spec message(message(), message_opts()) :: {:ok, map()} | {:error, term()}
  def message(content, opts \\ []) do
    with {:ok, _key} <- api_key() do
      body = build_request_body(content, opts)

      case do_request(body) do
        {:ok, response} -> parse_response(response)
        {:error, _} = error -> error
      end
    end
  end

  @doc "Streams text immediately and returns complete, validated provider content blocks."
  def stream(content, emit, opts \\ []) when is_function(emit, 1) do
    with {:ok, key} <- api_key() do
      do_stream(content, emit, opts, key)
    end
  end

  defp do_stream(content, emit, opts, key) do
    alias Backfill.Assistant.EventStream

    body = content |> build_request_body(opts) |> Map.put(:stream, true)

    into = fn {:data, chunk}, {request, response} ->
      state = Map.get(response.private, :assistant_stream, %EventStream{})

      case EventStream.feed(state, chunk, emit) do
        {:ok, next} ->
          {:cont,
           {request, %{response | private: Map.put(response.private, :assistant_stream, next)}}}

        {:error, reason} ->
          {:halt,
           {request, %{response | private: Map.put(response.private, :assistant_error, reason)}}}
      end
    end

    options =
      [url: @api_url, json: body, headers: request_headers(key), receive_timeout: 30_000]
      |> Keyword.merge(req_options())
      |> Keyword.merge(into: into, decode_body: false, retry: false)

    case Req.post(options) do
      {:ok, %{status: 200, private: %{assistant_error: reason}}} -> {:error, reason}
      {:ok, %{status: 200, private: %{assistant_stream: state}}} -> EventStream.finish(state)
      {:ok, %{status: status}} -> {:error, {:provider_status, status}}
      {:error, _error} -> {:error, :provider_unavailable}
    end
  end

  @doc """
  Check if the client is configured with an API key.
  """
  @spec configured?() :: boolean()
  def configured? do
    match?({:ok, _key}, api_key())
  end

  # Private functions

  defp build_request_body(content, opts) do
    messages = normalize_messages(content, opts)

    body = %{
      model: Keyword.get(opts, :model, default_model()),
      max_tokens: Keyword.get(opts, :max_tokens, default_max_tokens()),
      messages: messages
    }

    body
    |> maybe_add_system(opts)
    |> maybe_add_tools(opts)
    |> maybe_add_temperature(opts)
    |> maybe_add_stop_sequences(opts)
  end

  defp normalize_messages(content, opts) when is_binary(content) do
    base_messages = [%{role: "user", content: content}]

    case Keyword.get(opts, :tool_results) do
      nil -> base_messages
      results -> base_messages ++ tool_results_to_messages(results)
    end
  end

  defp normalize_messages(messages, _opts) when is_list(messages) do
    messages
  end

  defp tool_results_to_messages(results) do
    Enum.map(results, fn result ->
      %{
        role: "user",
        content: [
          %{
            type: "tool_result",
            tool_use_id: result.tool_use_id,
            content: result.content
          }
        ]
      }
    end)
  end

  defp maybe_add_system(body, opts) do
    case Keyword.get(opts, :system) do
      nil -> body
      system -> Map.put(body, :system, system)
    end
  end

  defp maybe_add_tools(body, opts) do
    case Keyword.get(opts, :tools) do
      nil -> body
      [] -> body
      tools -> Map.put(body, :tools, tools)
    end
  end

  defp maybe_add_temperature(body, opts) do
    case Keyword.get(opts, :temperature) do
      nil -> body
      temp -> Map.put(body, :temperature, temp)
    end
  end

  defp maybe_add_stop_sequences(body, opts) do
    case Keyword.get(opts, :stop_sequences) do
      nil -> body
      seqs -> Map.put(body, :stop_sequences, seqs)
    end
  end

  defp do_request(body, retry_count \\ 0) do
    with {:ok, key} <- api_key() do
      send_request(body, retry_count, key)
    end
  end

  defp send_request(body, retry_count, key) do
    Logger.debug("Anthropic API request", model: body[:model])

    req_opts =
      [
        url: @api_url,
        json: body,
        headers: request_headers(key),
        receive_timeout: 120_000
      ]
      |> Keyword.merge(req_options())
      |> Keyword.put(:retry, false)

    case Req.post(req_opts) do
      {:ok, %{status: 200, body: response_body}} ->
        {:ok, response_body}

      {:ok, %{status: 429} = response} ->
        handle_rate_limit(body, retry_count, response)

      {:ok, %{status: status, body: error_body}} ->
        details = provider_error_details(error_body)
        Logger.warning("Anthropic API error", status: status)
        {:error, {:api_error, status, details}}

      {:error, reason} ->
        Logger.warning("Anthropic API network error")
        handle_network_error(body, retry_count, reason)
    end
  end

  defp handle_rate_limit(body, retry_count, response) when retry_count < @max_retries do
    delay =
      case Req.Response.get_header(response, "retry-after") do
        [seconds] ->
          case Integer.parse(seconds) do
            {value, ""} when value >= 0 -> min(value, 60) * 1000
            _ -> @retry_delay_ms
          end

        _ ->
          (@retry_delay_ms * :math.pow(2, retry_count)) |> round()
      end

    Logger.warning("Rate limited, retrying in #{delay}ms", retry_count: retry_count)
    Process.sleep(delay)
    do_request(body, retry_count + 1)
  end

  defp handle_rate_limit(_body, _retry_count, response) do
    {:error, {:rate_limited, provider_error_details(response.body)}}
  end

  defp handle_network_error(body, retry_count, _reason) when retry_count < @max_retries do
    delay = (@retry_delay_ms * :math.pow(2, retry_count)) |> round()

    Logger.warning("Network error, retrying in #{delay}ms",
      retry_count: retry_count
    )

    Process.sleep(delay)
    do_request(body, retry_count + 1)
  end

  defp handle_network_error(_body, _retry_count, _reason) do
    {:error, {:network_error, :provider_unavailable}}
  end

  # Only provider-owned diagnostic categories and a bounded request identifier
  # may leave the client on an error path. Bodies can echo document contents.
  defp provider_error_details(body) when is_map(body) do
    type =
      case body["error"] do
        %{"type" => type} -> type
        _ -> nil
      end

    known_types =
      ~w(invalid_request_error authentication_error permission_error not_found_error request_too_large rate_limit_error api_error overloaded_error)

    type = if type in known_types, do: type, else: "provider_error"
    details = %{"error" => %{"type" => type}}

    case body["request_id"] do
      id when is_binary(id) and byte_size(id) <= 132 ->
        if Regex.match?(~r/\Areq_[A-Za-z0-9_]+\z/, id),
          do: Map.put(details, "request_id", id),
          else: details

      _ ->
        details
    end
  end

  defp provider_error_details(_body), do: %{"error" => %{"type" => "provider_error"}}

  defp parse_response(%{"content" => content} = response) when is_list(content) do
    parsed =
      Enum.flat_map(content, fn
        %{"type" => "text", "text" => text} when is_binary(text) ->
          [%{type: :text, text: text}]

        %{"type" => "tool_use", "id" => id, "name" => name, "input" => input}
        when is_binary(id) and is_binary(name) and is_map(input) ->
          [%{type: :tool_use, id: id, name: name, input: input}]

        _ ->
          []
      end)

    {:ok,
     %{
       id: response["id"],
       model: response["model"],
       role: response["role"],
       content: parsed,
       stop_reason: response["stop_reason"],
       usage: response["usage"]
     }}
  end

  defp parse_response(_response), do: {:error, :invalid_response}

  defp request_headers(key) do
    [
      {"x-api-key", key},
      {"anthropic-version", @api_version},
      {"anthropic-beta", "pdfs-2024-09-25"},
      {"content-type", "application/json"}
    ]
  end

  defp api_key do
    case Application.get_env(:backfill, __MODULE__, [])[:api_key] ||
           System.get_env("ANTHROPIC_API_KEY") do
      key when is_binary(key) ->
        case String.trim(key) do
          "" -> {:error, :not_configured}
          key -> {:ok, key}
        end

      _ ->
        {:error, :not_configured}
    end
  end

  defp default_model do
    Application.get_env(:backfill, __MODULE__, [])[:model] || @default_model
  end

  defp default_max_tokens do
    Application.get_env(:backfill, __MODULE__, [])[:max_tokens] || @default_max_tokens
  end

  defp req_options do
    Application.get_env(:backfill, __MODULE__, [])[:req_options] || []
  end
end
