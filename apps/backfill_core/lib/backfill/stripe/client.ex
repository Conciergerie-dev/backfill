# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Stripe.Client do
  @moduledoc """
  Narrow Stripe API client for host-owned platform services.

  Provides Stripe customer, Financial Connections, and invoice-payment requests.
  Financial Connections import transforms live in the dedicated native modules.
  """

  @api_base "https://api.stripe.com"
  @api_version "2023-10-16"

  def create_customer(params, api_key), do: post_resource("customers", params, api_key)

  def create_fc_session(params, api_key),
    do: post_resource("financial_connections/sessions", params, api_key)

  def get_fc_account(account_id, api_key),
    do: get_resource("financial_connections/accounts", account_id, api_key)

  def refresh_fc_account(account_id, features, api_key) do
    post_resource(
      "financial_connections/accounts/#{account_id}/refresh",
      %{features: features},
      api_key
    )
  end

  def disconnect_fc_account(account_id, api_key) do
    post_resource(
      "financial_connections/accounts/#{account_id}/disconnect",
      %{},
      api_key
    )
  end

  def list_fc_transactions(account_id, params, api_key) do
    query = URI.encode_query(Map.put(params, :account, account_id))

    request(
      method: :get,
      url: "#{@api_base}/v1/financial_connections/transactions?#{query}",
      headers: auth_headers(api_key)
    )
  end

  def create_checkout_session(params, api_key),
    do: post_resource("checkout/sessions", params, api_key)

  defp post_resource(resource, params, api_key) do
    request(
      method: :post,
      url: "#{@api_base}/v1/#{resource}",
      headers: auth_headers_form(api_key),
      form_body: encode_params(params)
    )
  end

  defp get_resource(resource, id, api_key) do
    request(
      method: :get,
      url: "#{@api_base}/v1/#{resource}/#{id}",
      headers: auth_headers(api_key)
    )
  end

  defp auth_headers(api_key) do
    [
      {"Authorization", "Bearer #{api_key}"},
      {"Stripe-Version", @api_version},
      {"Content-Type", "application/json"}
    ]
  end

  defp auth_headers_form(api_key) do
    [
      {"Authorization", "Bearer #{api_key}"},
      {"Stripe-Version", @api_version},
      {"Content-Type", "application/x-www-form-urlencoded"}
    ]
  end

  defp encode_params(params) when is_map(params) do
    params
    |> flatten_params([])
    |> Enum.map_join("&", fn {key, value} ->
      "#{key}=#{URI.encode_www_form(to_string(value))}"
    end)
  end

  defp flatten_params(params, prefix) when is_map(params) do
    Enum.flat_map(params, fn {key, value} ->
      new_key = if prefix == [], do: to_string(key), else: "#{Enum.join(prefix, "")}[#{key}]"
      flatten_params(value, [new_key])
    end)
  end

  defp flatten_params(params, prefix) when is_list(params) do
    params
    |> Enum.with_index()
    |> Enum.flat_map(fn {value, idx} ->
      flatten_params(value, ["#{Enum.join(prefix, "")}[#{idx}]"])
    end)
  end

  defp flatten_params(value, prefix), do: [{Enum.join(prefix, ""), value}]

  defp request(opts) do
    method = Keyword.fetch!(opts, :method)
    url = Keyword.fetch!(opts, :url)
    headers = Keyword.get(opts, :headers, [])
    form_body = Keyword.get(opts, :form_body)

    req_opts = [
      method: method,
      url: url,
      headers: headers,
      retry: :transient,
      max_retries: 3,
      retry_delay: fn attempt -> :timer.seconds(2 ** attempt) end
    ]

    req_opts =
      if form_body do
        Keyword.put(req_opts, :body, form_body)
      else
        req_opts
      end

    req_opts =
      case Application.get_env(:backfill_core, :stripe_req_options) do
        opts when is_list(opts) -> Keyword.merge(req_opts, opts)
        _ -> req_opts
      end

    Req.request(req_opts)
    |> handle_response()
  end

  defp handle_response({:ok, %Req.Response{status: status, body: body}})
       when status in 200..299 do
    {:ok, body}
  end

  defp handle_response({:ok, %Req.Response{status: 404}}), do: {:error, :not_found}

  defp handle_response({:ok, %Req.Response{status: 401}}), do: {:error, :unauthorized}

  defp handle_response({:ok, %Req.Response{status: 429, headers: headers}}) do
    {:error, {:rate_limited, retry_after(headers)}}
  end

  defp handle_response({:ok, %Req.Response{status: status, body: body}}) when status >= 400 do
    {:error, {:api_error, status, body}}
  end

  defp handle_response({:error, exception}) do
    {:error, {:request_failed, Exception.message(exception)}}
  end

  defp retry_after(headers) do
    headers
    |> Enum.find_value(fn
      {"retry-after", value} -> parse_retry_after(value)
      _ -> nil
    end)
    |> Kernel.||(60)
  end

  defp parse_retry_after(value) when is_binary(value) do
    case Integer.parse(value) do
      {seconds, ""} -> seconds
      _ -> 60
    end
  end

  defp parse_retry_after([value | _]) when is_binary(value), do: parse_retry_after(value)
  defp parse_retry_after(_value), do: 60
end
