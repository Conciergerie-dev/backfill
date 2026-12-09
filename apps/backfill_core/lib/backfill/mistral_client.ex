# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.MistralClient do
  @moduledoc """
  HTTP client for Mistral's OCR endpoint (`POST /v1/ocr`), used for document extraction.

  Defaults to the EU endpoint so documents are processed in Europe.

      config :backfill, Backfill.MistralClient,
        api_key: System.get_env("MISTRAL_API_KEY"),
        base_url: "https://api.eu.mistral.ai",
        model: "mistral-ocr-latest"
  """

  require Logger

  @default_base_url "https://api.eu.mistral.ai"
  @default_model "mistral-ocr-latest"
  @max_retries 3
  @retry_delay_ms 1000

  @type document :: %{content_type: String.t(), data: binary()}

  @spec ocr(document(), keyword()) ::
          {:ok, map()}
          | {:error,
             :not_configured
             | {:api_error, pos_integer(), map()}
             | {:rate_limited, map()}
             | {:network_error, :provider_unavailable}
             | :invalid_response}
  def ocr(%{content_type: content_type, data: data}, opts \\ []) when is_binary(data) do
    with {:ok, key} <- api_key() do
      body =
        opts
        |> Keyword.get(:body, %{})
        |> Map.merge(%{model: model(), document: document_part(content_type, data)})

      request(body, key, 0)
    end
  end

  @spec configured?() :: boolean()
  def configured?, do: match?({:ok, _key}, api_key())

  @spec model() :: String.t()
  def model, do: config()[:model] || @default_model

  defp document_part("image/" <> _ = content_type, data),
    do: %{type: "image_url", image_url: data_url(content_type, data)}

  defp document_part(content_type, data),
    do: %{type: "document_url", document_url: data_url(content_type, data)}

  defp data_url(content_type, data), do: "data:#{content_type};base64," <> Base.encode64(data)

  defp request(body, key, retry_count) do
    options =
      [
        url: base_url() <> "/v1/ocr",
        json: body,
        auth: {:bearer, key},
        receive_timeout: 120_000
      ]
      |> Keyword.merge(req_options())
      |> Keyword.put(:retry, false)

    case Req.post(options) do
      {:ok, %{status: 200, body: response}} when is_map(response) ->
        {:ok, response}

      {:ok, %{status: 200}} ->
        {:error, :invalid_response}

      {:ok, %{status: 429} = response} when retry_count < @max_retries ->
        Process.sleep(retry_after_ms(response, retry_count))
        request(body, key, retry_count + 1)

      {:ok, %{status: 429}} ->
        {:error, {:rate_limited, %{"error" => %{"type" => "rate_limit_error"}}}}

      {:ok, %{status: status}} ->
        Logger.warning("Mistral API error", status: status)
        {:error, {:api_error, status, %{"error" => %{"type" => error_type(status)}}}}

      # A timed-out OCR may still run (and be billed) on Mistral's side: no second request.
      {:error, %Req.TransportError{reason: :timeout}} ->
        Logger.warning("Mistral API request timed out")
        {:error, {:network_error, :provider_unavailable}}

      {:error, _reason} when retry_count < @max_retries ->
        Logger.warning("Mistral API network error, retrying", retry_count: retry_count)
        Process.sleep(backoff_ms(retry_count))
        request(body, key, retry_count + 1)

      {:error, _reason} ->
        {:error, {:network_error, :provider_unavailable}}
    end
  end

  # Response bodies can echo document contents: only a category derived from the status leaves.
  defp error_type(401), do: "authentication_error"
  defp error_type(403), do: "permission_error"
  defp error_type(404), do: "not_found_error"
  defp error_type(413), do: "request_too_large"
  defp error_type(status) when status in 400..499, do: "invalid_request_error"
  defp error_type(_status), do: "api_error"

  defp retry_after_ms(response, retry_count) do
    with [seconds] <- Req.Response.get_header(response, "retry-after"),
         {value, ""} when value >= 0 <- Integer.parse(seconds) do
      min(value, 60) * 1000
    else
      _ -> backoff_ms(retry_count)
    end
  end

  defp backoff_ms(retry_count), do: round(@retry_delay_ms * :math.pow(2, retry_count))

  defp api_key do
    case config()[:api_key] || System.get_env("MISTRAL_API_KEY") do
      key when is_binary(key) ->
        case String.trim(key) do
          "" -> {:error, :not_configured}
          key -> {:ok, key}
        end

      _ ->
        {:error, :not_configured}
    end
  end

  defp base_url, do: config()[:base_url] || @default_base_url
  defp req_options, do: config()[:req_options] || []
  defp config, do: Application.get_env(:backfill, __MODULE__, [])
end
